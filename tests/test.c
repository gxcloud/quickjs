#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"

#ifndef TEST_SOURCE_DIR
#define TEST_SOURCE_DIR "."
#endif

static const char *test_files[] = {
    TEST_SOURCE_DIR "/tests/language.js",
    TEST_SOURCE_DIR "/tests/builtins.js",
    TEST_SOURCE_DIR "/tests/objects.js",
    TEST_SOURCE_DIR "/tests/classes.js",
    TEST_SOURCE_DIR "/tests/edge-cases.js",
    TEST_SOURCE_DIR "/tests/async.js",
    TEST_SOURCE_DIR "/tests/deep-structures.js",
    TEST_SOURCE_DIR "/tests/negative-weird.js",
};

static char *read_file(const char *path, size_t *size)
{
    FILE *file = fopen(path, "rb");
    char *data;
    long length;

    if (!file) {
        perror(path);
        return NULL;
    }
    if (fseek(file, 0, SEEK_END) || (length = ftell(file)) < 0 ||
        fseek(file, 0, SEEK_SET)) {
        perror(path);
        fclose(file);
        return NULL;
    }
    data = malloc((size_t)length + 1);
    if (!data || fread(data, 1, (size_t)length, file) != (size_t)length) {
        fprintf(stderr, "could not read %s\n", path);
        free(data);
        fclose(file);
        return NULL;
    }
    fclose(file);
    data[length] = '\0';
    *size = (size_t)length;
    return data;
}

static void print_exception(JSContext *ctx, const char *prefix)
{
    JSValue exception = JS_GetException(ctx);
    const char *message = JS_ToCString(ctx, exception);
    fprintf(stderr, "%s%s\n", prefix, message ? message : "JavaScript exception");
    if (message)
        JS_FreeCString(ctx, message);
    JS_FreeValue(ctx, exception);
}

int main(void)
{
    JSRuntime *rt = JS_NewRuntime();
    size_t i;
    int failed = 0;

    if (!rt) {
        fputs("could not create QuickJS runtime\n", stderr);
        return 1;
    }

    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) {
        fputs("could not create QuickJS context\n", stderr);
        JS_FreeRuntime(rt);
        return 1;
    }

    for (i = 0; i < sizeof(test_files) / sizeof(test_files[0]); i++) {
        size_t size;
        char *source;
        JSValue result;
        int ok = 1;

        source = read_file(test_files[i], &size);
        if (!source) {
            failed++;
            continue;
        }
        {
            char *wrapped = malloc(size + 3);
            if (!wrapped) {
                free(source);
                failed++;
                continue;
            }
            wrapped[0] = '{';
            memcpy(wrapped + 1, source, size);
            wrapped[size + 1] = '}';
            wrapped[size + 2] = '\0';
            result = JS_Eval(ctx, wrapped, size + 2, test_files[i], JS_EVAL_TYPE_GLOBAL);
            free(wrapped);
        }
        free(source);
        if (JS_IsException(result)) {
            print_exception(ctx, "FAIL: ");
            ok = 0;
        }
        JS_FreeValue(ctx, result);

        if (ok) {
            int job_result;
            JSContext *job_ctx;
            while ((job_result = JS_ExecutePendingJob(rt, &job_ctx)) > 0)
                ;
            if (job_result < 0) {
                print_exception(job_ctx, "FAIL pending job: ");
                ok = 0;
            }
        }
        printf("%s %s\n", ok ? "PASS" : "FAIL", test_files[i]);
        failed += !ok;
    }

    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    printf("%zu files, %d failed\n",
           sizeof(test_files) / sizeof(test_files[0]), failed);
    return failed != 0;
}
