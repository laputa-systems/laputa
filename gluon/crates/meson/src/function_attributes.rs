/// The code that uses each function attribute, from Meson's `c_function_attributes.py`. It is based
/// on Autoconf Archive's `ax_gcc_func_attribute.m4`:
///
/// Copyright (c) 2013 Gabriele Svelto <gabriele.svelto@gmail.com>
///
/// Copying and distribution of this file, with or without modification, are
/// permitted in any medium without royalty provided the copyright notice
/// and this notice are preserved. This file is offered as-is, without any
/// warranty.
pub fn attribute_check_code(attribute: &str, cpp: bool) -> Option<&'static str> {
    Some(match (attribute, cpp) {
        ("alias", true) => r#"extern "C" {int foo(void) { return 0; }}int bar(void) __attribute__((alias("foo")));"#,
        ("ifunc", true) => r#"extern "C" {int my_foo(void) { return 0; }int (*resolve_foo(void))(void) { return my_foo; }}int foo(void) __attribute__((ifunc("resolve_foo")));"#,
        ("alias", _) => r#"int foo(void) { return 0; }
int bar(void) __attribute__((alias("foo")));"#,
        ("aligned", _) => "int foo(void) __attribute__((aligned(32)));",
        ("alloc_size", _) => "void *foo(int a) __attribute__((alloc_size(1)));",
        ("always_inline", _) => "inline __attribute__((always_inline)) int foo(void) { return 0; }",
        ("artificial", _) => "inline __attribute__((artificial)) int foo(void) { return 0; }",
        ("cold", _) => "int foo(void) __attribute__((cold));",
        ("const", _) => "int foo(void) __attribute__((const));",
        ("constructor", _) => "int foo(void) __attribute__((constructor));",
        ("constructor_priority", _) => "int foo( void ) __attribute__((__constructor__(65535/2)));",
        ("counted_by", _) => "struct foo {\nunsigned int count;\nchar bar[] __attribute__((counted_by(count)));\n};",
        ("deprecated", _) => r#"int foo(void) __attribute__((deprecated("")));"#,
        ("destructor", _) => "int foo(void) __attribute__((destructor));",
        ("dllexport", _) => "__declspec(dllexport) int foo(void) { return 0; }",
        ("dllimport", _) => "__declspec(dllimport) int foo(void);",
        ("error", _) => r#"int foo(void) __attribute__((error("")));"#,
        ("externally_visible", _) => "int foo(void) __attribute__((externally_visible));",
        ("fallthrough", _) => "int foo( void ) {\nswitch (0) {\ncase 1: __attribute__((fallthrough));\ncase 2: break;\n}\nreturn 0;\n};",
        ("flatten", _) => "int foo(void) __attribute__((flatten));",
        ("format", _) => "int foo(const char * p, ...) __attribute__((format(printf, 1, 2)));",
        ("format_arg", _) => "char * foo(const char * p) __attribute__((format_arg(1)));",
        ("force_align_arg_pointer", _) => "__attribute__((force_align_arg_pointer)) int foo(void) { return 0; }",
        ("gnu_inline", _) => "inline __attribute__((gnu_inline)) int foo(void) { return 0; }",
        ("hot", _) => "int foo(void) __attribute__((hot));",
        ("ifunc", _) => r#"int my_foo(void) { return 0; }static int (*resolve_foo(void))(void) { return my_foo; }int foo(void) __attribute__((ifunc("resolve_foo")));"#,
        ("leaf", _) => "__attribute__((leaf)) int foo(void) { return 0; }",
        ("malloc", _) => "int *foo(void) __attribute__((malloc));",
        ("noclone", _) => "int foo(void) __attribute__((noclone));",
        ("noinline", _) => "__attribute__((noinline)) int foo(void) { return 0; }",
        ("nonnull", _) => "int foo(char * p) __attribute__((nonnull(1)));",
        ("noreturn", _) => "int foo(void) __attribute__((noreturn));",
        ("nothrow", _) => "int foo(void) __attribute__((nothrow));",
        ("null_terminated_string_arg", _) => "int foo(const char * p) __attribute__((null_terminated_string_arg(1)));",
        ("optimize", _) => "__attribute__((optimize(3))) int foo(void) { return 0; }",
        ("packed", _) => "struct __attribute__((packed)) foo { int bar; };",
        ("pure", _) => "int foo(void) __attribute__((pure));",
        ("returns_nonnull", _) => "int *foo(void) __attribute__((returns_nonnull));",
        ("section", _) => r#"#if defined(__APPLE__) && defined(__MACH__)
extern int foo __attribute__((section("__BAR,__bar")));
#else
extern int foo __attribute__((section(".bar")));
#endif"#,
        ("sentinel", _) => "int foo(const char *bar, ...) __attribute__((sentinel));",
        ("unused", _) => "int foo(void) __attribute__((unused));",
        ("used", _) => "int foo(void) __attribute__((used));",
        ("vector_size", _) => "__attribute__((vector_size(32))); int foo(void) { return 0; }",
        ("visibility", _) => r#"int foo_def(void) __attribute__((visibility("default"))); int foo_def(void) { return 0; }
int foo_hid(void) __attribute__((visibility("hidden"))); int foo_hid(void) { return 0; }
int foo_int(void) __attribute__((visibility("internal"))); int foo_int(void) { return 0; }"#,
        ("visibility:default", _) => r#"int foo(void) __attribute__((visibility("default"))); int foo(void) { return 0; }"#,
        ("visibility:hidden", _) => r#"int foo(void) __attribute__((visibility("hidden"))); int foo(void) { return 0; }"#,
        ("visibility:internal", _) => r#"int foo(void) __attribute__((visibility("internal"))); int foo(void) { return 0; }"#,
        ("visibility:protected", _) => r#"int foo(void) __attribute__((visibility("protected"))); int foo(void) { return 0; }"#,
        ("warning", _) => r#"int foo(void) __attribute__((warning("")));"#,
        ("warn_unused_result", _) => "int foo(void) __attribute__((warn_unused_result));",
        ("weak", _) => "int foo(void) __attribute__((weak));",
        ("weakref", _) => r#"static int foo(void) { return 0; }
static int var(void) __attribute__((weakref("foo")));"#,
        ("retain", _) => "__attribute__((retain)) int x;",
        _ => return None,
    })
}
