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
};

/// Options for evaluating ordinary global JavaScript source.
pub const EvalOptions = struct {
    /// A diagnostic source name used in stack traces. This does not open a file.
    filename: [:0]const u8 = "<input>",
};

/// State retained at a stable address for QuickJS's custom allocator callbacks.
const AllocatorState = struct {
    allocator: std.mem.Allocator,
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
        self.allocator.destroy(self.allocator_state);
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
