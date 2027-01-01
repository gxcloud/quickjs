//! Zig-facing wrapper for the QuickJS embedding API.
//!
//! Runtime, context, module, and value handles are explicitly owned. Release
//! child handles before their parent, and keep each handle at a stable address
//! while child handles refer to it.

const std = @import("std");
const quickjs = @import("quickjs_c");

/// Errors surfaced by the wrapper. QuickJS stores detailed JavaScript
/// exceptions on the context; retrieve the pending value with `Context.getException`.
pub const Error = error{
    OutOfMemory,
    RuntimeInitFailed,
    ContextInitFailed,
    JavaScriptException,
    NotCallable,
    InvalidValue,
    ModuleLoadFailed,
    ModuleAlreadyRegistered,
    DuplicateExport,
};

/// Options for evaluating ordinary global JavaScript source.
pub const EvalOptions = struct {
    /// A diagnostic source name used in stack traces. This does not open a file.
    filename: [:0]const u8 = "<input>",
};

/// State retained at a stable address for QuickJS's custom allocator callbacks.
/// A Zig callback exposed as a JavaScript function in a registered native module.
/// The `Context`, receiver, and argument values are borrowed for this call. The
/// returned value must be owned and remains owned by QuickJS after return.
pub const NativeFunction = *const fn (
    context: *Context,
    receiver: Value,
    arguments: []const Value,
) anyerror!Value;

/// One named function exported from a native ES module.
pub const NativeExport = struct {
    name: [:0]const u8,
    function: NativeFunction,
};

const OwnedNativeExport = struct {
    name: [:0]u8,
    function: NativeFunction,
};

const OwnedNativeModule = struct {
    name: [:0]u8,
    exports: []OwnedNativeExport,
};

/// Stable state retained for QuickJS allocator and native-module callbacks.
const AllocatorState = struct {
    allocator: std.mem.Allocator,
    native_modules: std.ArrayList(OwnedNativeModule) = .empty,
};

/// Convert QuickJS's allocator callback state to the Zig state allocated by
/// `Runtime.init`.
fn allocatorStateFrom(malloc_state: ?*quickjs.JSMallocState) ?*AllocatorState {
    const state = malloc_state orelse return null;
    const opaque_pointer = state.@"opaque" orelse return null;
    return @ptrCast(@alignCast(opaque_pointer));
}

/// Allocate a payload plus a size header. The header lets QuickJS's free and
/// usable-size callbacks honor Zig allocators, which require the original size.
fn quickjsAllocate(malloc_state: ?*quickjs.JSMallocState, requested_size: usize) callconv(.c) ?*anyopaque {
    const state = allocatorStateFrom(malloc_state) orelse return null;
    const allocation_size = std.math.add(usize, requested_size, @sizeOf(usize)) catch return null;
    const allocation = state.allocator.alignedAlloc(u8, .of(usize), allocation_size) catch return null;

    const stored_size: *usize = @ptrCast(@alignCast(allocation.ptr));
    stored_size.* = requested_size;
    return @ptrCast(allocation.ptr + @sizeOf(usize));
}

/// Release an allocation created by `quickjsAllocate` or `quickjsReallocate`.
fn quickjsFree(malloc_state: ?*quickjs.JSMallocState, payload: ?*anyopaque) callconv(.c) void {
    const state = allocatorStateFrom(malloc_state) orelse return;
    const payload_pointer = payload orelse return;
    const aligned_payload: [*]align(@alignOf(usize)) u8 = @ptrCast(@alignCast(payload_pointer));
    const allocation_pointer = aligned_payload - @sizeOf(usize);
    const stored_size: *usize = @ptrCast(allocation_pointer);
    const allocation_size = stored_size.* + @sizeOf(usize);
    state.allocator.free(allocation_pointer[0..allocation_size]);
}

/// Resize an allocation while preserving the size header expected by the
/// matching free callback.
fn quickjsReallocate(
    malloc_state: ?*quickjs.JSMallocState,
    payload: ?*anyopaque,
    requested_size: usize,
) callconv(.c) ?*anyopaque {
    if (payload == null) return quickjsAllocate(malloc_state, requested_size);
    if (requested_size == 0) {
        quickjsFree(malloc_state, payload);
        return null;
    }

    const state = allocatorStateFrom(malloc_state) orelse return null;
    const aligned_payload: [*]align(@alignOf(usize)) u8 = @ptrCast(@alignCast(payload.?));
    const allocation_pointer = aligned_payload - @sizeOf(usize);
    const stored_size: *usize = @ptrCast(allocation_pointer);
    const old_allocation_size = stored_size.* + @sizeOf(usize);
    const new_allocation_size = std.math.add(usize, requested_size, @sizeOf(usize)) catch return null;
    const resized_allocation = state.allocator.realloc(
        allocation_pointer[0..old_allocation_size],
        new_allocation_size,
    ) catch return null;

    const new_stored_size: *usize = @ptrCast(@alignCast(resized_allocation.ptr));
    new_stored_size.* = requested_size;
    return @ptrCast(resized_allocation.ptr + @sizeOf(usize));
}

/// Report the requested payload size, excluding the private size header.
fn quickjsUsableSize(payload: ?*const anyopaque) callconv(.c) usize {
    const payload_pointer = payload orelse return 0;
    const aligned_payload: [*]align(@alignOf(usize)) const u8 = @ptrCast(@alignCast(payload_pointer));
    const allocation_pointer = aligned_payload - @sizeOf(usize);
    const stored_size: *const usize = @ptrCast(allocation_pointer);
    return stored_size.*;
}

/// Construct the zero-payload JS `undefined` value using QuickJS's tagged
/// value representation. Keeping this helper in Zig avoids a C shim.
fn undefinedValue() quickjs.JSValue {
    return .{
        .u = .{ .uint64 = 0 },
        .tag = quickjs.JS_TAG_UNDEFINED,
    };
}

/// QuickJS callback table that delegates engine allocations to the supplied
/// Zig allocator.
const quickjs_allocator_callbacks = quickjs.JSMallocFunctions{
    .js_malloc = quickjsAllocate,
    .js_free = quickjsFree,
    .js_realloc = quickjsReallocate,
    .js_malloc_usable_size = quickjsUsableSize,
};

/// Copy a byte slice into allocator-owned, zero-terminated storage for QuickJS.
fn duplicateSentinel(allocator: std.mem.Allocator, bytes: []const u8) Error![:0]u8 {
    const duplicate = allocator.allocSentinel(u8, bytes.len, 0) catch return error.OutOfMemory;
    @memcpy(duplicate[0..bytes.len], bytes);
    return duplicate;
}

/// Free the copied module names and export names owned by the runtime state.
fn deinitNativeModules(state: *AllocatorState) void {
    for (state.native_modules.items) |module| {
        for (module.exports) |exported_function| state.allocator.free(exported_function.name);
        state.allocator.free(module.exports);
        state.allocator.free(module.name);
    }
    state.native_modules.deinit(state.allocator);
}

/// Find a previously registered module by the canonical specifier QuickJS
/// passes to its module loader.
fn findNativeModule(state: *AllocatorState, module_specifier: []const u8) ?usize {
    for (state.native_modules.items, 0..) |module, module_index| {
        if (std.mem.eql(u8, module.name[0..module.name.len], module_specifier)) return module_index;
    }
    return null;
}

/// QuickJS calls this when a module import needs loading. Registered native
/// modules are materialized as C modules; unknown specifiers are left unresolved.
fn loadNativeModule(
    raw_context: ?*quickjs.JSContext,
    module_name: [*c]const u8,
    opaque_pointer: ?*anyopaque,
) callconv(.c) ?*quickjs.JSModuleDef {
    const context_pointer = raw_context orelse return null;
    const opaque_state = opaque_pointer orelse return null;
    const state: *AllocatorState = @ptrCast(@alignCast(opaque_state));
    const module_specifier = std.mem.span(module_name);
    const module_index = findNativeModule(state, module_specifier) orelse return null;
    const module = state.native_modules.items[module_index];

    const module_definition = quickjs.JS_NewCModule(context_pointer, module.name.ptr, initializeNativeModule) orelse return null;
    const module_index_value = quickjs.JS_NewInt32(context_pointer, @intCast(module_index));
    if (quickjs.JS_SetModulePrivateValue(context_pointer, module_definition, module_index_value) < 0) return null;

    for (module.exports) |exported_function| {
        if (quickjs.JS_AddModuleExport(context_pointer, module_definition, exported_function.name.ptr) < 0) return null;
    }
    return module_definition;
}

/// Initialize a registered module by creating its JavaScript-callable exports.
fn initializeNativeModule(
    raw_context: ?*quickjs.JSContext,
    module_definition: ?*quickjs.JSModuleDef,
) callconv(.c) c_int {
    const context_pointer = raw_context orelse return -1;
    const definition = module_definition orelse return -1;
    const raw_runtime = quickjs.JS_GetRuntime(context_pointer) orelse return -1;
    const opaque_state = quickjs.JS_GetRuntimeOpaque(raw_runtime) orelse return -1;
    const state: *AllocatorState = @ptrCast(@alignCast(opaque_state));

    const module_index_value = quickjs.JS_GetModulePrivateValue(context_pointer, definition);
    defer quickjs.JS_FreeValue(context_pointer, module_index_value);
    var module_index: i32 = -1;
    if (quickjs.JS_ToInt32(context_pointer, &module_index, module_index_value) < 0 or module_index < 0) return -1;
    const module = state.native_modules.items[@intCast(module_index)];

    for (module.exports, 0..) |exported_function, export_index| {
        const callback_index = globalExportIndex(state, @intCast(module_index), export_index) orelse return -1;
        const function_value = quickjs.JS_NewCFunctionMagic(
            context_pointer,
            nativeFunctionTrampoline,
            exported_function.name.ptr,
            0,
            quickjs.JS_CFUNC_generic_magic,
            callback_index,
        );
        if (quickjs.JS_IsException(function_value) != 0) return -1;
        if (quickjs.JS_SetModuleExport(context_pointer, definition, exported_function.name.ptr, function_value) < 0) return -1;
    }
    return 0;
}

/// Convert a module/export pair to a compact index carried by QuickJS's
/// function `magic` field.
fn globalExportIndex(state: *const AllocatorState, module_index: usize, export_index: usize) ?c_int {
    var global_index: usize = export_index;
    for (state.native_modules.items[0..module_index]) |module| global_index += module.exports.len;
    return std.math.cast(c_int, global_index);
}

/// Dispatch a QuickJS native function call into its registered Zig callback.
fn nativeFunctionTrampoline(
    raw_context: ?*quickjs.JSContext,
    receiver_value: quickjs.JSValue,
    argument_count: c_int,
    raw_arguments: [*c]quickjs.JSValue,
    callback_index: c_int,
) callconv(.c) quickjs.JSValue {
    const context_pointer = raw_context orelse return quickjs.JS_ThrowInternalError(null, "Missing JavaScript context");
    const raw_runtime = quickjs.JS_GetRuntime(context_pointer) orelse return quickjs.JS_ThrowInternalError(context_pointer, "Missing QuickJS runtime");
    const opaque_state = quickjs.JS_GetRuntimeOpaque(raw_runtime) orelse return quickjs.JS_ThrowInternalError(context_pointer, "Missing Zig runtime state");
    const state: *AllocatorState = @ptrCast(@alignCast(opaque_state));
    const callback = nativeFunctionAt(state, callback_index) orelse return quickjs.JS_ThrowInternalError(context_pointer, "Unknown Zig native function");
    if (argument_count < 0) return quickjs.JS_ThrowInternalError(context_pointer, "Invalid argument count");

    var runtime_handle = Runtime{
        .allocator = state.allocator,
        .allocator_state = state,
        .raw_runtime = raw_runtime,
    };
    var context_handle = Context{ .runtime = &runtime_handle, .raw_context = context_pointer };
    const borrowed_receiver = Value{ .context = &context_handle, .raw_value = receiver_value };
    const borrowed_arguments: []const quickjs.JSValue = if (argument_count == 0)
        &.{}
    else
        raw_arguments[0..@intCast(argument_count)];
    const wrapped_arguments = state.allocator.alloc(Value, borrowed_arguments.len) catch {
        return quickjs.JS_ThrowInternalError(context_pointer, "Out of memory preparing Zig function arguments");
    };
    defer state.allocator.free(wrapped_arguments);
    for (borrowed_arguments, 0..) |argument, index| {
        wrapped_arguments[index] = .{ .context = &context_handle, .raw_value = argument };
    }

    const returned_value = callback(&context_handle, borrowed_receiver, wrapped_arguments) catch {
        return quickjs.JS_ThrowInternalError(context_pointer, "Zig native function failed");
    };
    return returned_value.raw_value;
}

/// Look up a registered callback by the global index stored in QuickJS's
/// function magic value.
fn nativeFunctionAt(state: *const AllocatorState, callback_index: c_int) ?NativeFunction {
    if (callback_index < 0) return null;
    var remaining_index: usize = @intCast(callback_index);
    for (state.native_modules.items) |module| {
        if (remaining_index < module.exports.len) return module.exports[remaining_index].function;
        remaining_index -= module.exports.len;
    }
    return null;
}

/// Owns one QuickJS runtime and the Zig allocator backing its engine memory.
pub const Runtime = struct {
    allocator: std.mem.Allocator,
    allocator_state: *AllocatorState,
    raw_runtime: *quickjs.JSRuntime,

    /// Create a runtime whose QuickJS allocations use `allocator`.
    /// The allocator itself must remain valid until this runtime is deinitialized.
    pub fn init(allocator: std.mem.Allocator) Error!Runtime {
        const allocator_state = allocator.create(AllocatorState) catch return error.OutOfMemory;
        allocator_state.* = .{ .allocator = allocator };

        const raw_runtime = quickjs.JS_NewRuntime2(&quickjs_allocator_callbacks, allocator_state) orelse {
            allocator.destroy(allocator_state);
            return error.RuntimeInitFailed;
        };
        quickjs.JS_SetRuntimeOpaque(raw_runtime, allocator_state);
        quickjs.JS_SetModuleLoaderFunc(raw_runtime, null, loadNativeModule, allocator_state);

        return .{
            .allocator = allocator,
            .allocator_state = allocator_state,
            .raw_runtime = raw_runtime,
        };
    }

    /// Release the runtime and all remaining runtime-owned QuickJS data.
    /// Contexts and values should already have been released.
    pub fn deinit(self: *Runtime) void {
        quickjs.JS_FreeRuntime(self.raw_runtime);
        deinitNativeModules(self.allocator_state);
        self.allocator.destroy(self.allocator_state);
    }

    /// Register a named native ES module whose exports are Zig callbacks.
    /// Register modules before compiling source that imports them. The current
    /// loader handles these registered modules but does not load JavaScript files.
    pub fn addNativeModule(self: *Runtime, name: [:0]const u8, exports: []const NativeExport) Error!void {
        if (findNativeModule(self.allocator_state, name) != null) return error.ModuleAlreadyRegistered;
        for (exports, 0..) |exported_function, export_index| {
            for (exports[0..export_index]) |previous_export| {
                if (std.mem.eql(u8, previous_export.name[0..previous_export.name.len], exported_function.name[0..exported_function.name.len])) {
                    return error.DuplicateExport;
                }
            }
        }

        const owned_name = try duplicateSentinel(self.allocator, name[0..name.len]);
        errdefer self.allocator.free(owned_name);
        const owned_exports = self.allocator.alloc(OwnedNativeExport, exports.len) catch return error.OutOfMemory;
        var initialized_exports: usize = 0;
        errdefer {
            for (owned_exports[0..initialized_exports]) |owned_export| self.allocator.free(owned_export.name);
            self.allocator.free(owned_exports);
        }
        for (exports, 0..) |exported_function, export_index| {
            owned_exports[export_index] = .{
                .name = try duplicateSentinel(self.allocator, exported_function.name[0..exported_function.name.len]),
                .function = exported_function.function,
            };
            initialized_exports += 1;
        }
        self.allocator_state.native_modules.append(self.allocator, .{
            .name = owned_name,
            .exports = owned_exports,
        }) catch return error.OutOfMemory;
    }

    /// Create a context with the standard ECMAScript built-ins.
    pub fn createContext(self: *Runtime) Error!Context {
        const raw_context = quickjs.JS_NewContext(self.raw_runtime) orelse return error.ContextInitFailed;
        return .{ .runtime = self, .raw_context = raw_context };
    }

    /// Execute queued promise jobs until the queue is empty and return the
    /// number of jobs executed. A failing job returns `JavaScriptException`.
    pub fn runJobs(self: *Runtime) Error!usize {
        var job_context: ?*quickjs.JSContext = null;
        var executed_jobs: usize = 0;

        while (true) {
            const result = quickjs.JS_ExecutePendingJob(self.raw_runtime, &job_context);
            if (result == 0) return executed_jobs;
            if (result < 0) return error.JavaScriptException;
            executed_jobs += 1;
        }
    }
};

/// Owns a QuickJS context. It must be released before its parent runtime.
pub const Context = struct {
    runtime: *Runtime,
    raw_context: *quickjs.JSContext,

    /// Release this context and its context-owned values.
    pub fn deinit(self: *Context) void {
        quickjs.JS_FreeContext(self.raw_context);
    }

    /// Evaluate source as a normal global script. Use `compileModule` for ES
    /// module syntax and module namespace access.
    pub fn eval(self: *Context, source: []const u8, options: EvalOptions) Error!Value {
        const result = quickjs.JS_Eval(
            self.raw_context,
            source.ptr,
            source.len,
            options.filename.ptr,
            quickjs.JS_EVAL_TYPE_GLOBAL,
        );
        if (quickjs.JS_IsException(result) != 0) return error.JavaScriptException;
        return .{ .context = self, .raw_value = result };
    }

    /// Compile ES module source without evaluating its body. Module dependency
    /// resolution is delegated to QuickJS; this wrapper does not install a
    /// custom module loader.
    pub fn compileModule(self: *Context, source: []const u8, filename: [:0]const u8) Error!Module {
        const result = quickjs.JS_Eval(
            self.raw_context,
            source.ptr,
            source.len,
            filename.ptr,
            quickjs.JS_EVAL_TYPE_MODULE | quickjs.JS_EVAL_FLAG_COMPILE_ONLY,
        );
        if (quickjs.JS_IsException(result) != 0) return error.JavaScriptException;
        return .{ .context = self, .raw_module = result };
    }

    /// Take ownership of the pending JavaScript exception value. Call this
    /// after an operation returns `error.JavaScriptException`.
    pub fn getException(self: *Context) Value {
        return .{
            .context = self,
            .raw_value = quickjs.JS_GetException(self.raw_context),
        };
    }
};

/// Owns a compiled ES module value.
pub const Module = struct {
    context: *Context,
    raw_module: quickjs.JSValue,

    /// Release the compiled module handle.
    pub fn deinit(self: *Module) void {
        quickjs.JS_FreeValue(self.context.raw_context, self.raw_module);
    }

    /// Ask QuickJS to resolve this module's dependencies. This requires a
    /// loader to be configured when imports are present; this wrapper currently
    /// does not provide a loader callback.
    pub fn resolve(self: *Module) Error!void {
        if (quickjs.JS_ResolveModule(self.context.raw_context, self.raw_module) < 0) {
            return error.ModuleLoadFailed;
        }
    }

    /// Evaluate the compiled module and return its evaluation result.
    pub fn evaluate(self: *Module) Error!Value {
        const result = quickjs.JS_EvalFunction(
            self.context.raw_context,
            quickjs.JS_DupValue(self.context.raw_context, self.raw_module),
        );
        if (quickjs.JS_IsException(result) != 0) return error.JavaScriptException;
        return .{ .context = self.context, .raw_value = result };
    }

    /// Return the module namespace object. The returned value is owned by the
    /// caller and must be deinitialized.
    pub fn namespace(self: *Module) Value {
        const module_definition: *quickjs.JSModuleDef = @ptrCast(@alignCast(self.raw_module.u.ptr));
        return .{
            .context = self.context,
            .raw_value = quickjs.JS_GetModuleNamespace(self.context.raw_context, module_definition),
        };
    }
};

/// An owned JavaScript value. Values must be released before their context.
pub const Value = struct {
    context: *Context,
    raw_value: quickjs.JSValue,

    /// Decrement the QuickJS reference count for this value.
    pub fn deinit(self: *Value) void {
        quickjs.JS_FreeValue(self.context.raw_context, self.raw_value);
    }

    /// Read a named property and return a newly owned value.
    pub fn get(self: *const Value, name: [:0]const u8) Error!Value {
        const property_value = quickjs.JS_GetPropertyStr(self.context.raw_context, self.raw_value, name.ptr);
        if (quickjs.JS_IsException(property_value) != 0) return error.JavaScriptException;
        return .{ .context = self.context, .raw_value = property_value };
    }

    /// Return whether this value is callable by JavaScript.
    pub fn isFunction(self: *const Value) bool {
        return quickjs.JS_IsFunction(self.context.raw_context, self.raw_value) != 0;
    }

    /// Convert this value using JavaScript truthiness rules.
    pub fn toBool(self: *const Value) bool {
        return quickjs.JS_ToBool(self.context.raw_context, self.raw_value) != 0;
    }

    /// Convert this value to a UTF-8 string using `allocator` for the returned
    /// copy. The caller owns the returned byte slice.
    pub fn toString(self: *const Value, allocator: std.mem.Allocator) Error![]u8 {
        const c_string = quickjs.JS_ToCString(self.context.raw_context, self.raw_value) orelse {
            return error.JavaScriptException;
        };
        defer quickjs.JS_FreeCString(self.context.raw_context, c_string);
        return allocator.dupe(u8, std.mem.span(c_string)) catch error.OutOfMemory;
    }

    /// Call this function value. Pass `this_value` to control JavaScript's
    /// receiver, or `null` to use `undefined` as the receiver.
    pub fn call(
        self: *const Value,
        this_value: ?*const Value,
        arguments: []const Value,
    ) Error!Value {
        if (!self.isFunction()) return error.NotCallable;

        const raw_arguments = self.context.runtime.allocator.alloc(quickjs.JSValue, arguments.len) catch {
            return error.OutOfMemory;
        };
        defer self.context.runtime.allocator.free(raw_arguments);

        for (arguments, 0..) |argument, index| {
            raw_arguments[index] = argument.raw_value;
        }

        const receiver = if (this_value) |value| value.raw_value else undefinedValue();
        const result = quickjs.JS_Call(
            self.context.raw_context,
            self.raw_value,
            receiver,
            @intCast(arguments.len),
            raw_arguments.ptr,
        );
        if (quickjs.JS_IsException(result) != 0) return error.JavaScriptException;
        return .{ .context = self.context, .raw_value = result };
    }

    /// Convert this value to an integer type supported by `std.math.cast`.
    /// JavaScript conversion errors and out-of-range Zig integers are reported
    /// separately.
    pub fn toInt(self: *const Value, comptime Integer: type) Error!Integer {
        var integer_value: i64 = 0;
        if (quickjs.JS_ToInt64(self.context.raw_context, &integer_value, self.raw_value) < 0) {
            return error.JavaScriptException;
        }
        return std.math.cast(Integer, integer_value) orelse error.InvalidValue;
    }

    /// Return the enumerable own string-property names. The returned list and
    /// every name are allocated with `allocator` and owned by the caller.
    pub fn ownPropertyNames(self: *const Value, allocator: std.mem.Allocator) Error![][]u8 {
        var property_table: ?[*]quickjs.JSPropertyEnum = null;
        var property_count: u32 = 0;
        const result = quickjs.JS_GetOwnPropertyNames(
            self.context.raw_context,
            &property_table,
            &property_count,
            self.raw_value,
            quickjs.JS_GPN_STRING_MASK | quickjs.JS_GPN_ENUM_ONLY,
        );
        if (result < 0) return error.JavaScriptException;
        defer quickjs.JS_FreePropertyEnum(self.context.raw_context, property_table, property_count);

        var names: std.ArrayList([]u8) = .empty;
        errdefer {
            for (names.items) |name| allocator.free(name);
            names.deinit(allocator);
        }

        const properties: []quickjs.JSPropertyEnum = if (property_table) |table|
            table[0..property_count]
        else
            &.{};

        for (properties) |property| {
            const property_name = quickjs.JS_AtomToCString(self.context.raw_context, property.atom) orelse {
                return error.OutOfMemory;
            };
            defer quickjs.JS_FreeCString(self.context.raw_context, property_name);

            const owned_name = allocator.dupe(u8, std.mem.span(property_name)) catch {
                return error.OutOfMemory;
            };
            names.append(allocator, owned_name) catch {
                allocator.free(owned_name);
                return error.OutOfMemory;
            };
        }

        return names.toOwnedSlice(allocator) catch error.OutOfMemory;
    }
};

/// Initialize a QuickJS runtime using the supplied Zig allocator.
pub fn init(allocator: std.mem.Allocator) Error!Runtime {
    return Runtime.init(allocator);
}

fn nativeAnswer(context: *Context, receiver: Value, arguments: []const Value) anyerror!Value {
    _ = receiver;
    if (arguments.len != 0) return error.InvalidValue;
    return context.eval("42", .{});
}

test "registered Zig callbacks are importable from ES modules" {
    var runtime = try Runtime.init(std.testing.allocator);
    defer runtime.deinit();
    const exports = [_]NativeExport{
        .{ .name = "answer", .function = nativeAnswer },
    };
    try runtime.addNativeModule("zig:test", &exports);

    var context = try runtime.createContext();
    defer context.deinit();
    var module = try context.compileModule(
        "import { answer } from 'zig:test'; export default answer();",
        "native-import.js",
    );
    defer module.deinit();
    try module.resolve();
    var evaluation = try module.evaluate();
    defer evaluation.deinit();
    var namespace = module.namespace();
    defer namespace.deinit();
    var default_export = try namespace.get("default");
    defer default_export.deinit();
    try std.testing.expectEqual(@as(i32, 42), try default_export.toInt(i32));
}

test "allocator-backed runtime evaluates scripts and calls functions" {
    var runtime = try Runtime.init(std.testing.allocator);
    defer runtime.deinit();
    var context = try runtime.createContext();
    defer context.deinit();

    var function = try context.eval("(value) => value + 1", .{});
    defer function.deinit();
    var argument = try context.eval("41", .{});
    defer argument.deinit();
    var result = try function.call(null, &.{argument});
    defer result.deinit();
    try std.testing.expectEqual(@as(i32, 42), try result.toInt(i32));
}

test "module compile and evaluate exposes namespace properties" {
    var runtime = try Runtime.init(std.testing.allocator);
    defer runtime.deinit();
    var context = try runtime.createContext();
    defer context.deinit();

    var module = try context.compileModule("export default { fetch() { return 42; } };", "worker.js");
    defer module.deinit();
    try module.resolve();

    var evaluation_result = try module.evaluate();
    defer evaluation_result.deinit();
    var module_namespace = module.namespace();
    defer module_namespace.deinit();
    var default_export = try module_namespace.get("default");
    defer default_export.deinit();
    var fetch_function = try default_export.get("fetch");
    defer fetch_function.deinit();
    try std.testing.expect(fetch_function.isFunction());

    const property_names = try default_export.ownPropertyNames(std.testing.allocator);
    defer {
        for (property_names) |name| std.testing.allocator.free(name);
        std.testing.allocator.free(property_names);
    }
    try std.testing.expectEqual(@as(usize, 1), property_names.len);
    try std.testing.expectEqualStrings("fetch", property_names[0]);
}
