# Musl static builder image for ntpd-rs binary prereleases.
#
# Toolchain bump: edit .rust-toolchain/stable/rust-toolchain.toml; this image
# reads the channel from it. Bump LLVM_* and RUSTUP_VERSION (plus their
# checksums) separately.
FROM oci.17166969.xyz/fleet/alpine@sha256:2d75a80170d9754876d0afe00242df944d95f78d69098c39b1651fcb5aa789c4
ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub
COPY --from=oci.17166969.xyz/owned-tools@sha256:17b15658eaa48a259182d74f7b3cef5269a3f706f88a29ac07ce511db32ede1e /opt/laputa /opt/laputa
ENV PATH=$PATH:/opt/laputa/bin

ARG TARGETARCH
ARG LLVM_VERSION=23.1.5
ARG LLVM_RELEASE_SHA=dc0d9b9
ARG RUSTUP_VERSION=1.29.2
ARG RUSTUP_X86_64_SHA256=2ba97d668c06dc4b1884f2a3fa6f4cf14b9bd0c1db379af7e4f87a705ff19edd
ARG RUSTUP_AARCH64_SHA256=7fdbb23acf6495efee2e371580c52b365917551b4835090a225c44ac30915235

RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    binutils=2.45.1-r1 \
    bash=5.3.9-r1 \
    file=5.47-r2 \
    make=4.4.1-r4 \
    strace=6.19-r1 \
    musl-dev=1.2.6-r3 \
    libgcc=15.2.0-r5 \
    tzdata=2026f-r0 \
    zip

# Rust links host proc-macros against -lgcc_s, which only gcc's package symlinks; the C
# compiler and linker driver is the owned clang.
RUN ln -s libgcc_s.so.1 /usr/lib/libgcc_s.so \
    && ln -s /opt/laputa/bin/clang /usr/local/bin/cc

# rustix requests libutil for Unix PTY support; musl provides those symbols in
# libc, so an empty archive satisfies the legacy library name without adding a
# glibc runtime dependency.
RUN ar rcs /usr/lib/libutil.a

# The `?cbust=1` query strings below defeat poisoned CDN cache entries:
# same versioned object, fresh cache key. Checksums still pin every byte.
# LLVM tools must be musl-linked to run in this Alpine image.
RUN case "$TARGETARCH" in \
        amd64) arch=x86_64; sum=c43f18f143cc17f49814b6c5dda8a1122d17b6bcdff9848b6f77e97b33026dfe ;; \
        arm64) arch=aarch64; sum=fe0a382993c36a04a505157b59503a7294db97e2ac9923e5630f8b393b78f118 ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && archive=/ntpd-rs/.work/tmp/llvm.tar.xz \
    && mkdir -p /ntpd-rs/.work/tmp \
    && for attempt in 1 2 3 4 5; do \
           wget --timeout=60 --tries=1 -O "$archive" "https://github.com/laputa-systems/llvm-prebuilt-musl/releases/download/llvm-musl-${LLVM_VERSION}-${LLVM_RELEASE_SHA}/clang+llvm-${LLVM_VERSION}-${arch}-linux-musl.tar.xz?cbust=1" \
               && echo "$sum  $archive" | sha256sum -c - && break; \
           echo "LLVM download attempt $attempt failed, retrying" >&2; \
           sleep 5; \
           [ "$attempt" -lt 5 ] || exit 1; \
       done \
    && mkdir -p /opt/llvm-musl \
    && tar xf "$archive" -C /opt/llvm-musl --strip-components=1 \
    && test -f /opt/llvm-musl/lib/libclang.so \
    && rm "$archive"

RUN case "$TARGETARCH" in \
        amd64) arch=x86_64; sum=$RUSTUP_X86_64_SHA256 ;; \
        arm64) arch=aarch64; sum=$RUSTUP_AARCH64_SHA256 ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && init=/ntpd-rs/.work/tmp/rustup-init \
    && for attempt in 1 2 3 4 5; do \
           wget --timeout=60 --tries=1 -O "$init" "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${arch}-unknown-linux-musl/rustup-init?cbust=1" \
               && echo "$sum  $init" | sha256sum -c - && break; \
           echo "rustup download attempt $attempt failed, retrying" >&2; \
           sleep 5; \
           [ "$attempt" -lt 5 ] || exit 1; \
       done \
    && chmod +x "$init" \
    && "$init" -y --default-toolchain none \
    && rm "$init"

ENV PATH="/opt/llvm-musl/bin:/root/.cargo/bin:$PATH" \
    CC="/opt/llvm-musl/bin/clang" \
    AR="/opt/llvm-musl/bin/llvm-ar" \
    RANLIB="/opt/llvm-musl/bin/llvm-ranlib" \
    LIBRARY_PATH="/opt/llvm-musl/lib" \
    LIBCLANG_PATH="/opt/llvm-musl/lib" \
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER="/opt/llvm-musl/bin/clang" \
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER="/opt/llvm-musl/bin/clang"

COPY .rust-toolchain/stable/rust-toolchain.toml /tmp/rust-toolchain.toml
RUN channel="$(sed -n 's/^channel *= *"\(.*\)"/\1/p' /tmp/rust-toolchain.toml)" \
    && test -n "$channel" \
    && rustup toolchain install "$channel" \
        --target x86_64-unknown-linux-musl \
        --target aarch64-unknown-linux-musl \
        --component rust-src \
    && rustup default "$channel" \
    && rm /tmp/rust-toolchain.toml

# Host proc-macro links search rustc's target library directory for CRT
# startup objects. Keep those objects available there without changing the
# target's build-std Rust flags.
RUN host_libdir="$(rustc --print target-libdir)" \
    && for obj in crtbegin.o crtbeginS.o crtbeginT.o crtend.o crtendS.o; do \
        ln -sf "/opt/llvm-musl/lib/clang/23/lib/linux/$obj" "$host_libdir/$obj"; \
    done

# Alpine keeps these libraries outside the Rust musl target directory.
RUN host_libdir="$(rustc --print target-libdir)" \
    && ln -sf /usr/lib/libgcc_s.so.1 "$host_libdir/libgcc_s.so" \
    && ln -sf /usr/lib/libgcc_s.so.1 "$host_libdir/libgcc_s.so.1" \
    && ln -sf /usr/lib/libc.so "$host_libdir/libc.so"

RUN cat > /usr/local/bin/musl-cargo <<'EOF' \
    && chmod +x /usr/local/bin/musl-cargo
#!/bin/sh
set -eu

target=${MUSL_TARGET:?MUSL_TARGET is required}
case "$target" in
    x86_64-unknown-linux-musl)
        loader=/lib/ld-musl-x86_64.so.1
        ;;
    aarch64-unknown-linux-musl)
        loader=/lib/ld-musl-aarch64.so.1
        ;;
    *)
        exec cargo "$@"
        ;;
esac

mode=${MUSL_BUILD_MODE:-static}
native="-L native=/usr/lib"
release="-Cpanic=abort"
case "$mode" in
    static|test|driver)
        flags=$native
        ;;
    release-static)
        flags="$native $release"
        ;;
    release-dynamic)
        flags="$native $release -Ctarget-feature=-crt-static -Clink-arg=-dynamic-linker=$loader"
        ;;
    *)
        echo "musl-cargo: unknown build mode: $mode" >&2
        exit 2
        ;;
    esac

target_env=$(printf '%s' "$target" | tr '[:lower:]-' '[:upper:]_')
linker_var="CARGO_TARGET_${target_env}_LINKER"
rustflags_var="CARGO_TARGET_${target_env}_RUSTFLAGS"
export "$linker_var=clang"
if [ "$mode" = driver ] || [ "$mode" = test ]; then
    # Cargo builds proc-macro and test-support crates for the container host,
    # where target-scoped flags do not apply. Keep those links on the same
    # musl CRT path as the instrumented binary.
    unset CARGO_ENCODED_RUSTFLAGS
    export RUSTFLAGS="$flags"
else
    export "$rustflags_var=$flags"
fi
exec cargo "$@"
EOF
