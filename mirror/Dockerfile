# syntax=docker/dockerfile:1
# The fleet Alpine root ships no OpenSSL and already carries the libcurl runtime
# libraries (brotli, c-ares, libidn2, libpsl, nghttp2, zlib, zstd) that the
# Graviola curl companion links.
FROM oci.17166969.xyz/fleet/alpine@sha256:2d75a80170d9754876d0afe00242df944d95f78d69098c39b1651fcb5aa789c4 AS builder

ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    libgcc=15.2.0-r5 \
    musl-dev=1.2.6-r3

ADD --checksum=sha256:c43f18f143cc17f49814b6c5dda8a1122d17b6bcdff9848b6f77e97b33026dfe https://github.com/laputa-systems/llvm-prebuilt-musl/releases/download/llvm-musl-23.1.5-dc0d9b9/clang+llvm-23.1.5-x86_64-linux-musl.tar.xz /tmp/llvm.tar.xz
RUN mkdir -p /opt/llvm-musl \
    && tar xf /tmp/llvm.tar.xz -C /opt/llvm-musl --strip-components=1 \
    && rm /tmp/llvm.tar.xz

ADD --checksum=sha256:d46bb3eedfccb24df2923cfaacc31a869dd11c275daf24c5f65aafc7b49541d9 https://github.com/laputa-systems/rustup/releases/download/fleet-c162cc6c7/rustup-init-x86_64-unknown-linux-musl /rustup-init
ADD --checksum=sha256:069bc78d21146e15f5e53c470e1137104c2360e798f7a9817f11cc48c7bedbd4 https://oci.17166969.xyz/v2/fleet/cargo/blobs/sha256:069bc78d21146e15f5e53c470e1137104c2360e798f7a9817f11cc48c7bedbd4 /cargo-component.tar.xz
ADD --checksum=sha256:b0da8a2b46db2545a008bdde12a46bd159dd86e6515fc65de8df3e1bd61d0e6e https://oci.17166969.xyz/v2/fleet/cargo/blobs/sha256:b0da8a2b46db2545a008bdde12a46bd159dd86e6515fc65de8df3e1bd61d0e6e /curl-companion.tar.xz
RUN chmod +x /rustup-init \
    && /rustup-init -y --default-toolchain none \
    && rm /rustup-init

ENV PATH="/opt/llvm-musl/bin:/root/.cargo/bin:$PATH" \
    CC="/opt/llvm-musl/bin/clang" \
    AR="/opt/llvm-musl/bin/llvm-ar" \
    RANLIB="/opt/llvm-musl/bin/llvm-ranlib" \
    CC_X86_64_UNKNOWN_LINUX_MUSL="/opt/llvm-musl/bin/clang" \
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER="rust-lld" \
    CFLAGS_x86_64_unknown_linux_musl="--target=x86_64-unknown-linux-musl -I/usr/include"

# The local toolchain pin is for native development; pin the MUSL build to a
# nightly that publishes the cross-target component and invoke it explicitly.
ARG MUSL_TOOLCHAIN=nightly-2026-04-20
RUN rustup toolchain install "$MUSL_TOOLCHAIN" \
    --target x86_64-unknown-linux-musl \
    && mkdir /tmp/cargo-component /tmp/curl-companion \
    && tar -xJf /cargo-component.tar.xz -C /tmp/cargo-component \
    && tar -xJf /curl-companion.tar.xz -C /tmp/curl-companion \
    && echo '87faf4f2d5d07639acbcceb3fab6b00fffc1cdde3ffde5f503b17e71749da489  /tmp/cargo-component/cargo-nightly-x86_64-unknown-linux-musl/cargo/bin/cargo' | sha256sum -c - \
    && echo 'e76ade4400b61036c0b23d8fba923e2d2f48f9d52f128f01fb93f46b6a0efec6  /tmp/curl-companion/curl-companion/lib/libcurl.so.4' | sha256sum -c - \
    && destination="$(rustup which --toolchain "$MUSL_TOOLCHAIN" cargo)" \
    && install -m755 /tmp/cargo-component/cargo-nightly-x86_64-unknown-linux-musl/cargo/bin/cargo "$destination" \
    && install -m755 /tmp/curl-companion/curl-companion/lib/libcurl.so.4 /usr/lib/libcurl.so.4 \
    && ldd "$destination" > /tmp/cargo-runtime-libraries \
    && ! grep -E 'lib(ssl|crypto)\.so' /tmp/cargo-runtime-libraries \
    && "$destination" -Vv > /tmp/cargo-version \
    && grep -F 'rustls-ffi/0.15.7/rustls/0.23.46/graviola' /tmp/cargo-version >/dev/null \
    && rm -rf /cargo-component.tar.xz /curl-companion.tar.xz /tmp/cargo-component /tmp/curl-companion

# Host proc-macro crates link dynamically while Cargo is building. The musl
# rustup sysroot does not always expose the Alpine libc and libgcc_s names
# that rust-lld searches for, so install stable symlinks in the host target
# libdir.
RUN host_libdir="$(rustc --print target-libdir)" \
    && ln -sf /usr/lib/libgcc_s.so.1 "${host_libdir}/libgcc_s.so" \
    && ln -sf /usr/lib/libgcc_s.so.1 "${host_libdir}/libgcc_s.so.1" \
    && ln -sf /usr/lib/libc.so "${host_libdir}/libc.so"

WORKDIR /build
COPY . .

RUN cargo +"$MUSL_TOOLCHAIN" build --locked --bins --target x86_64-unknown-linux-musl --release

FROM scratch
# Build-only artifact image: `mirror-build-x86_64-musl` copies the static
# binary out of this stage with `--output type=local`. It is never run, so
# it carries no CA store. Production runs on the Ubuntu host and verifies
# HTTPS against the host system trust store; no bundle is shipped here.
COPY --from=builder /build/target/x86_64-unknown-linux-musl/release/laputa-mirror /
