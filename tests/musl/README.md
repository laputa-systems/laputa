# Qualify packaged floating-point parsing

Build the `musl` package with `make build PKGS=musl`. Extract its `payload.tar.gz` into an empty root. Set `ROOT` to that root's absolute path and `ARCH` to the native target, `x86_64` or `aarch64`. Use Clang with the host mold linker. Create `.work/tmp` before compiling.

```sh
clang --target="$ARCH-linux-musl" --ld-path="$(command -v mold)" -nostdlib -static \
  -fno-stack-protector -I "$ROOT/usr/include" \
  "$ROOT/usr/lib/crt1.o" "$ROOT/usr/lib/crti.o" tests/musl/qualify.c \
  -L "$ROOT/usr/lib" -lc "$ROOT/usr/lib/libclang_rt.builtins-$ARCH.a" \
  "$ROOT/usr/lib/crtn.o" -o .work/tmp/musl-float-qualification
.work/tmp/musl-float-qualification corpus tests/musl/decimal-corpus.txt
.work/tmp/musl-float-qualification semantics
```

The corpus command requires round-to-nearest and compares binary32 and binary64 bits and complete input consumption. The separate semantics command checks bits and errno in all four rounding modes. It exits nonzero for every mismatch. LAP-102 records the known failures.

`decimal-corpus.txt` selects 1,451 rows from [parse-number-fxx-test-data](https://github.com/nigeltao/parse-number-fxx-test-data) revision `55d79b184b7d8fac2e143e89dc19b766ec4e54b8`. The upstream Apache-2.0 license is in `LICENSE`. The selected rows come from `more-test-cases`, `google-wuffs`, `lemire-fast-float`, and `ibm-fpgen`. The selection retains decimal strings of at most 64 characters and exponents of at most three digits. Within each file, group rows by whether the expected binary32 and binary64 exponent fields represent zero or subnormal, normal, or infinity. Take up to 128 evenly spaced rows from each group in source order, then remove duplicates. The upstream binary16 column remains in the data but is not tested.

The corpus provides round-to-nearest expectations from Go. It does not cover binary80 or binary128, errno, hexadecimal syntax, directed rounding, all decimal representations, or locale behavior. The semantics cases cover representative exact and inexact subnormals, signed zero, normal boundaries, and overflow. They use tininess after rounding for the normal boundary errno expectations. [POSIX requires `ERANGE` for underflow](https://pubs.opengroup.org/onlinepubs/9799919799/functions/strtod.html), while ISO C leaves underflow errno implementation-defined; exact subnormals are not underflows under the selected inexact-tininess policy.
