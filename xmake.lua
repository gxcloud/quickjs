set_project("quickjs")
set_version("2026-06-04")
set_xmakever("2.8.0")

-- This project intentionally supports Linux only.
set_allowedplats("linux")
set_toolchains("clang")

add_rules("mode.debug", "mode.release")
set_languages("gnu11")
add_defines("_GNU_SOURCE", 'CONFIG_VERSION="2026-06-04"', {public = true})
add_cflags("-fwrapv", {tools = {"gcc", "clang"}})

-- Core embeddable engine only. quickjs-libc.c, command-line tools, tests,
-- and generators are deliberately not part of this library target.
target("quickjs")
    set_kind("static")
    add_files("src/quickjs.c", "src/dtoa.c", "src/libregexp.c", "src/libunicode.c", "src/cutils.c")
    add_headerfiles("src/quickjs.h")
    add_includedirs("src", {public = true})
    add_syslinks("m", "dl", "pthread", {public = true})

target("quickjs-tests")
    set_kind("binary")
    set_default(false)
    add_files("tests/test.c")
    add_defines('TEST_SOURCE_DIR="' .. os.projectdir() .. '"')
    add_deps("quickjs")
