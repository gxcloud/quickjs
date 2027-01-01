# QuickJS embeddable library

This repository packages the QuickJS JavaScript engine as a Linux static library and provides both the original C API and a Zig wrapper. It includes the engine, but no command-line shell or `quickjs-libc` host helpers. The embedding application decides how to provide I/O, host functions, and module loading.

## Zig API

The Zig wrapper targets Zig 0.17.1 or newer. It is allocator-first: a `Runtime` passes the supplied `std.mem.Allocator` to QuickJS for engine allocations.

### Build and import

Build the library and run the Zig wrapper tests:

```sh
zig build
zig build test
```

In another Zig package, add this repository as a dependency and import the `quickjs` module exposed by its `build.zig`:

```zig
const quickjs = @import("quickjs");
```

### Evaluate a script

`Context.eval` runs ordinary JavaScript as global script source and returns an owned `Value`. Its optional filename is diagnostic metadata for errors and stack traces; it does not read a file.

```zig
const std = @import("std");
const quickjs = @import("quickjs");

pub fn main() !void {
    var runtime = try quickjs.init(std.heap.page_allocator);
    defer runtime.deinit();

    var context = try runtime.createContext();
    defer context.deinit();

    var result = try context.eval("6 * 7", .{ .filename = "example.js" });
    defer result.deinit();

    const answer = try result.toInt(i32);
    std.debug.print("answer = {d}\n", .{answer});
}
```

You can evaluate a function expression, inspect its value, and call it from Zig:

```zig
var function = try context.eval("(value) => value + 1", .{});
defer function.deinit();
var argument = try context.eval("41", .{});
defer argument.deinit();
var result = try function.call(null, &.{argument});
defer result.deinit();
const answer = try result.toInt(i32); // 42
```

The first `call` argument is the JavaScript receiver (`this`). `null` means `undefined`. Arguments are borrowed for the duration of the call; the returned value is owned by the caller.

### Values, properties, and strings

`Value.get(name)` reads a property and returns an owned value. `isFunction()` checks whether a value is callable. `ownPropertyNames(allocator)` returns enumerable own string-property names; the caller must free each name and the returned slice with the allocator passed to it. It does not include inherited properties or symbols.

`Value.toString(allocator)` returns an allocator-owned UTF-8 byte slice. `toInt(T)` performs JavaScript integer conversion and then checks whether the result fits in the requested Zig integer type. `toBool()` follows JavaScript truthiness rules.

All values belong to their context. A value must not be used after its context is deinitialized, and a context must not be used after its runtime is deinitialized. Release values first, then contexts, then the runtime; `defer` in that order is the usual pattern.

### Exceptions and pending jobs

Most QuickJS operations that throw return `error.JavaScriptException`. The exception remains pending on the context. Retrieve it with `Context.getException()` and inspect it as a normal owned `Value`, for example with `toString`:

```zig
const allocator = std.heap.page_allocator;
const result = context.eval("throw new Error('bad input')", .{}) catch |err| {
    if (err == error.JavaScriptException) {
        var exception = context.getException();
        defer exception.deinit();
        const message = try exception.toString(allocator);
        defer allocator.free(message);
        std.debug.print("JavaScript threw: {s}\n", .{message});
    }
    return err;
};
defer result.deinit();
```

QuickJS queues promise reactions as jobs. `Runtime.runJobs()` runs queued jobs until the queue is empty and returns the number executed. If a job throws, it returns `error.JavaScriptException`. The current wrapper does not yet expose the job context from that failure, nor provide a promise-await abstraction or an event loop.

### ES modules

Use `Context.compileModule` to compile module source, then resolve and evaluate it. `Module.namespace()` gives an owned namespace value, from which exports—including `default`—can be read using ordinary property operations.

```zig
var module = try context.compileModule(
    "export default { fetch() { return 42; } };",
    "worker.js",
);
defer module.deinit();
try module.resolve();

var evaluation = try module.evaluate();
defer evaluation.deinit();
var namespace = module.namespace();
defer namespace.deinit();
var default_export = try namespace.get("default");
defer default_export.deinit();
var fetch = try default_export.get("fetch");
defer fetch.deinit();
if (fetch.isFunction()) {
    // Call it with fetch.call(&default_export, &.{ ... }) when arguments exist.
}
```

This is a low-level module API, not a worker abstraction. The wrapper currently does not install a module loader, resolve imported source, or expose a standalone static import-list parser. Modules without unresolved imports work; imports require a loader integration that is not included in this wrapper yet. Dynamic imports and host-specific module policies are likewise left to the embedding application.

### Expose a Zig function as an ES module export

Register a native module on the runtime before compiling JavaScript that imports it. Each export is a Zig function with the wrapper's `NativeFunction` signature:

```zig
fn answer(
    context: *quickjs.Context,
    receiver: quickjs.Value,
    arguments: []const quickjs.Value,
) anyerror!quickjs.Value {
    _ = receiver;
    if (arguments.len != 0) return error.InvalidValue;

    // Return an owned JS value. More commonly, construct a result from the
    // arguments using the conversion helpers or evaluate a small JS expression.
    return context.eval("42", .{});
}

try runtime.addNativeModule("zig:math", &.{
    .{ .name = "answer", .function = answer },
});
```

The JavaScript module can import and call that export with ordinary ES-module syntax:

```js
import { answer } from "zig:math";
export default answer();
```

The host can then compile and resolve that source with `Context.compileModule`, evaluate it, and inspect its namespace as described above. The wrapper installs a loader for registered Zig modules; unknown specifiers are not resolved by it.

The `Context`, `receiver`, and argument values passed to a native callback are borrowed for the duration of the callback and must not be deinitialized or retained. The callback must return an owned `Value`; ownership transfers to QuickJS. If the callback returns a Zig error, QuickJS receives a generic JavaScript internal error because Zig errors cannot unwind across the C callback boundary. Validate and convert arguments in the callback; detailed custom exception construction is not yet part of this Zig wrapper.

This is native-module registration, not a worker abstraction. The built-in loader handles registered Zig modules only; loading JavaScript files, combining this with another module loader, and applying host-specific resolution policy are not implemented by the current wrapper. `Value.call` remains the separate API for calling JavaScript functions from Zig.

### Allocator and ownership details

The allocator passed to `quickjs.init` is used for QuickJS runtime allocations through QuickJS's custom allocator hooks. It must remain valid until `Runtime.deinit` completes. The wrapper keeps the allocator state at a stable address for the runtime lifetime. Helper results such as names and converted strings use the allocator explicitly passed to those methods.

Keep `Runtime`, `Context`, `Module`, and `Value` handles at stable addresses while child handles refer to them. Do not copy handles and deinitialize both copies: each handle represents one owned QuickJS reference. The API uses explicit `deinit` methods rather than hidden cleanup.

## C API

The original QuickJS public API is available in `src/quickjs.h`. A minimal C embedding creates a runtime with `JS_NewRuntime()`, creates a context with `JS_NewContext()`, evaluates with `JS_Eval()`, and releases values, context, and runtime using the matching `JS_Free*` functions. See the header for the complete API and ownership rules.

Build the C library and tests with [xmake](https://xmake.io/):

```sh
xmake
xmake build quickjs-tests
xmake run quickjs-tests
```

The static archive is written under `build/<platform>/<arch>/<mode>/`. The C target propagates its Linux link requirements through xmake. This project currently targets Linux only.
