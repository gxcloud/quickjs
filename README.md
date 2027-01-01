# QuickJS embeddable library

This repository builds the QuickJS JavaScript engine as a Linux static library. It does not include a command-line shell or the upstream `quickjs-libc` host helpers; the embedding application supplies its own I/O, module loading, and other host integrations.

## Build

Install [xmake](https://xmake.io/) and a C toolchain, then run:

```sh
xmake                 # builds build/<platform>/<arch>/<mode>/libquickjs.a
xmake build quickjs-tests
xmake run quickjs-tests
```

The public API header is `src/quickjs.h`. Link the produced archive with `-lm -ldl -lpthread` (or use the link requirements propagated by the xmake target). Debug and release builds can be selected with `xmake f -m debug` or `xmake f -m release`.

## Minimal C embedding

```c
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"

int main(void)
{
    JSRuntime *rt = JS_NewRuntime();
    if (!rt)
        return 1;

    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) {
        JS_FreeRuntime(rt);
        return 1;
    }

    const char *source = "let answer = 6 * 7; answer";
    JSValue result = JS_Eval(ctx, source, strlen(source),
                             "<embedded>", JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(result)) {
        JSValue exception = JS_GetException(ctx);
        const char *message = JS_ToCString(ctx, exception);
        fprintf(stderr, "JavaScript error: %s\n",
                message ? message : "(could not stringify exception)");
        if (message)
            JS_FreeCString(ctx, message);
        JS_FreeValue(ctx, exception);
        JS_FreeValue(ctx, result);
        JS_FreeContext(ctx);
        JS_FreeRuntime(rt);
        return 1;
    }

    int32_t answer;
    if (JS_ToInt32(ctx, &answer, result) == 0)
        printf("answer = %d\n", answer);
    JS_FreeValue(ctx, result);

    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    return 0;
}
```

## Core lifecycle and API notes

- Create one `JSRuntime` with `JS_NewRuntime()`, then one or more `JSContext`s with `JS_NewContext(rt)`. A context provides the standard ECMAScript built-ins. Contexts on the same runtime share runtime-level state and can exchange values only through the supported QuickJS APIs.
- Evaluate source with `JS_Eval(ctx, source, length, filename, flags)`. Use `JS_EVAL_TYPE_GLOBAL` for scripts or `JS_EVAL_TYPE_MODULE` for modules. The source does not need a trailing NUL when its length is supplied.
- A returned `JSValue` is owned by the caller. Release it with `JS_FreeValue(ctx, value)`. Convert strings with `JS_ToCString()` and release the returned buffer with `JS_FreeCString()`.
- On `JS_IsException(value)`, retrieve the pending exception using `JS_GetException(ctx)`. The exception is itself an owned value and must be freed.
- Release contexts before their runtime: `JS_FreeContext(ctx)`, then `JS_FreeRuntime(rt)`. Do not use values or contexts after releasing their owner.
- Promise callbacks are queued as jobs. Call `JS_ExecutePendingJob(rt, &job_ctx)` until it returns `0`; a negative result indicates a job threw, and the exception is retrieved from `job_ctx` with `JS_GetException()`.
- Check the return values of conversions and API calls. Many functions report errors by setting a pending JavaScript exception.

For the complete API, declarations, flags, and ownership details, see `src/quickjs.h`. This project currently targets Linux only and is distributed under the terms in `LICENSE`.
