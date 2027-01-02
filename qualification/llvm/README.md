# Pinned LLVM development archive versus Mesa

Investigation for LAP-270, at Laputa `aec3823f31593c0f92013e862048f02c80392513`.
**Do not switch Mesa yet.** The published development archives are not the
same configuration as `llvm-static`: both enable zlib, and their static LLVM
Support archive actually references zlib. Mesa disables zlib, and `llvm-static`
sets `LLVM_ENABLE_ZLIB=OFF`. Reusing this release would introduce zlib code and a
link input into the Mesa LLVM closure, despite Mesa's own `-Dzlib=disabled`.
It would not be the requested like-for-like consolidation.

The specific producer change needed for a like-for-like development product is
`LLVM_ENABLE_ZLIB=OFF` in the CMake configuration that builds the LLVM static
libraries, with matching generated headers and `llvm-config` and a new pinned
release. Do not merely omit `libz.a`: the current libraries have unresolved zlib
references. The pinned producer deliberately enables zlib so lld can read
compressed debug sections (including Rust musl objects), so changing the shared
configuration also changes the toolchain. Preserve and separately prove that
linker capability before choosing how to provide a zlib-free library product;
this investigation does not authorize a producer change or a second build.
Matching this option alone does not qualify the replacement: the unresolved
items below still need proof. Mesa and `packages/llvm-static` remain unchanged.

## Inputs and file inventory

The release is `llvm-musl-23.1.5-dc0d9b9`, producer revision
`dc0d9b96ab4c5ddb11e308303e0129a559f2235d`. The toolchain recipe names only
the base tarball (`packages/llvm-toolchain/PKGBUILD.xsh:29-47`). The separate
release assets are:

| Development asset | SHA-256 |
| --- | --- |
| `clang+llvm-23.1.5-x86_64-linux-musl-dev.tar.xz` | `cbc92a14a2bbb6c0e52bb6efc1fd1b23000351e40336afb2ceac53df7e45c3f6` |
| `clang+llvm-23.1.5-aarch64-linux-musl-dev.tar.xz` | `cf6e217a470dbe7b0b19ac10fccb8859ee29db8685a04bb1489ee04efa4b1d62` |

Both matched the release `checksums` asset. That asset itself has GitHub API
SHA-256 `bd5c28c451f8a077bd3d7ba1beeaa26c5a7d81f4c9e7201a2034ba1daab80024`.
These checksums establish identity with the public release, not reproducibility.
The public GitHub release API was used because `gh release view` returned 4
without authentication; no credentials were read.

Every path in each development archive is **not qualified as a replacement**
until the configuration and remaining integration checks are resolved. The
following commands produce a line with that decision and category for *every*
installed archive entry, rather than a guessed list of Mesa inputs. Run them
from this worktree; scratch stays under `.work/tmp`. Directories are entries too.

```sh
mkdir -p .work/tmp
export TMPDIR="$PWD/.work/tmp"
cd .work/tmp
base=https://github.com/laputa-systems/llvm-prebuilt-musl/releases/download/llvm-musl-23.1.5-dc0d9b9
for f in checksums clang+llvm-23.1.5-x86_64-linux-musl-dev.tar.xz clang+llvm-23.1.5-aarch64-linux-musl-dev.tar.xz; do
  curl --fail --silent --show-error --location --retry 1 "$base/$f" --output "$f" || exit $?
done
grep -- '-dev.tar.xz' checksums | sha256sum -c
for a in x86_64 aarch64; do
  tar -tJf "clang+llvm-23.1.5-$a-linux-musl-dev.tar.xz" | cut -d/ -f2- > "$a.paths"
  awk '{ if ($0 ~ /^bin\/llvm-config$/) kind="config"; else if ($0 ~ /^include\//) kind="headers"; else if ($0 ~ /^lib\/libLLVM.*\.a$/) kind="llvm-archive"; else if ($0 == "lib/libz.a") kind="zlib-archive"; else if ($0 ~ /^lib\/cmake\//) kind="cmake"; else kind="other"; print "not-qualified", kind, $0 }' "$a.paths" > "$a.decisions"
  wc -l "$a.paths" "$a.decisions"
done
diff -u x86_64.paths aarch64.paths
```

Observed exits: downloads 0; checksum 0, both `OK`; inventory 0 with 2,648
entries and decisions per architecture; normalized path diff 0. Both archives
contain 1 `bin/llvm-config`, 2,483 `include/` entries (including directories,
LLVM headers, `zlib.h` and `zconf.h`), 119 `lib/libLLVM*.a`, `lib/libz.a`,
42 `lib/cmake/` entries, and the `libRemarks.so` symlink and
`libRemarks.so.23.1` shared library. These are dev-archive paths relative to
the top-level directory. `llvm-static` installs LLVM libraries and headers,
removes CMake exports/share, and installs `llvm-config` separately
(`packages/llvm-static/PKGBUILD.xsh:154-169`); it does not declare an
individual generated file manifest. Thus this is a complete inventory of the
published dev files, **not** a file-for-file diff against an actual locally
built `llvm-static` payload. A real installed-payload manifest comparison is
pending. In particular, dev archive extras are not permission to put a shared
LLVM/Remarks library or zlib into Mesa's runtime closure.

## Configuration and artifact observations

Producer cache and build-script references below are Git paths at the pinned
producer revision, not the producer checkout's current working tree. `Mesa`
means the options in `packages/mesa/PKGBUILD.xsh:229-265` and `llvm-static`
means `packages/llvm-static/PKGBUILD.xsh:61-169`.

| Property | Evidence and disposition |
| --- | --- |
| Version | Both dev `include/llvm/Config/llvm-config.h` files say 23.1.5; x86 `llvm-config --version` says 23.1.5. The source archive version and SHA-256 `fb50b1eac93ddeb3aa8dab4cfe324dff74f4a9c2bdee6160c9e36188f8d06a6e` match the recipe and producer `llvm-source.env`. Version matches, not patched-source identity. |
| Patches | Producer applies `patches/0001-llvm23-dse-use-iterative-dominance-walk.patch` to DeadStoreElimination; Laputa instead patches Python requirement and host-triple discovery. They are not identical source trees. Inspect producer `patches/README.md`, `scripts/apply-patches.sh`, and recipe lines 69-107. Behavioral equivalence remains unproved. |
| RTTI | Mesa `-Dcpp_rtti=false`, recipe `LLVM_ENABLE_RTTI=OFF`, producer cache OFF; x86 `llvm-config --has-rtti` says `NO`. Matches for x86; aarch64 runtime query pending. |
| Exceptions | Producer cache `LLVM_ENABLE_EH=OFF`; x86 `--cxxflags` reports `-fno-exceptions -fno-rtti`. Recipe does not explicitly set EH; effective local cache/flags need verification. |
| zlib | Producer cache ON, headers on both architectures `LLVM_ENABLE_ZLIB 1`, and `nm -u libLLVMSupport.a` reports `compress2`, `crc32`, `uncompress` on both. x86 `--link-static --system-libs core executionengine mcjit native` returns `-lrt -ldl -lm -lz`. Recipe OFF and Mesa disabled: **mismatch**. |
| zstd | Producer cache OFF, both generated headers `LLVM_ENABLE_ZSTD 0`; recipe OFF and Mesa disabled. Matches observed settings. |
| libxml2 | Producer cache OFF; recipe OFF, Mesa disables `xmlconfig`. Matching configured policy; actual linked dependency audit remains pending. |
| PIC | Recipe `LLVM_ENABLE_PIC=ON`; producer does not explicitly set that option for LLVM libraries. Whole-archive shared links of `libLLVMSupport.a` and `libLLVMMCJIT.a` passed with no TEXTREL dynamic tag on each architecture, using cross-capable `ld.lld`; this is a representative check, not proof for every member/archive or the actual Mesa link. Producer's explicit `CMAKE_POSITION_INDEPENDENT_CODE=ON` in its script is for mimalloc, and its runtime cache setting is for runtimes, not proof of the LLVM archive flags. |
| C++ and ABI | Producer stage 2 uses stage-1 clang++ with `LLVM_ENABLE_LIBCXX=ON`; x86 `--cxxflags` has `-stdlib=libc++`; both Support archives have undefined `std::__1` symbols. Both `abi-breaking.h` files report ABI-breaking checks 0 and reverse iteration 0. The Laputa wrapper supplies libc++ from the toolchain. Actual C++ ABI compatibility, effective local ABI settings and a final static libc++ link are not established. |
| Targets and triples | Both dev archives contain both X86 and AArch64 backends; `llvm-static` builds only its native backend. x86 `llvm-config --targets-built` returns `X86 AArch64`, `--host-target` returns `x86_64-unknown-linux-musl`; the installed x86 header instead defines `LLVM_HOST_TRIPLE` as `x86_64-unknown-linux-gnu` (aarch64 header similarly says `aarch64-unknown-linux-gnu`). Resolve the header/config inconsistency and assess Mesa's use before replacing. |
| CPU flags | Laputa wrappers default to `-march=x86-64-v3` and `-march=armv8-a` (`packages/llvm-toolchain/PKGBUILD.xsh:397-404,459-465`). The pinned producer stage-2 CMake arguments/cache do not explicitly set `-march`/`-mcpu`; it uses stage-1 clang. Effective compile commands and actual minimum ISA of both artifacts are not established. The comparison script's *current* producer CPU flags are from another revision and must not be attributed to this release. |
| Static link and files | x86 `llvm-config --link-static --libfiles core executionengine mcjit native` returned 54 paths, all present in the dev tree; order is printed by `--libs`. Mesa uses a larger actual component set, and its archive order, cross-host `llvm-config` execution, relocated paths and final no-`libLLVM`/no-`libc++` runtime dependencies are not proven. |

Representative artifact commands, after downloading and verifying as above:

```sh
for a in x86_64 aarch64; do
  tar -xJf "clang+llvm-23.1.5-$a-linux-musl-dev.tar.xz"
  d="$PWD/clang+llvm-23.1.5-$a-linux-musl"
  grep -n -E 'LLVM_HOST_TRIPLE|LLVM_NATIVE_ARCH|LLVM_VERSION|LLVM_ENABLE_ZLIB|LLVM_ENABLE_ZSTD' "$d/include/llvm/Config/llvm-config.h"
  grep -n -E 'LLVM_ENABLE_ABI_BREAKING_CHECKS|LLVM_ENABLE_REVERSE_ITERATION' "$d/include/llvm/Config/abi-breaking.h"
  nm -u "$d/lib/libLLVMSupport.a" | grep -E ' (compress2|crc32|uncompress)$' | sort -u
  if [ "$a" = x86_64 ]; then em=elf_x86_64; else em=aarch64linux; fi
  for lib in libLLVMSupport.a libLLVMMCJIT.a; do
    ld.lld -m "$em" -shared --whole-archive "$d/lib/$lib" --no-whole-archive -o "$TMPDIR/pic-$a-$lib.so"
    readelf -d "$TMPDIR/pic-$a-$lib.so" | grep TEXTREL || echo 'no TEXTREL dynamic tag'
  done
done
d="$PWD/clang+llvm-23.1.5-x86_64-linux-musl"
for args in '--version' '--host-target' '--targets-built' '--has-rtti' '--cxxflags' '--ldflags' '--link-static --libs core executionengine mcjit native' '--link-static --system-libs core executionengine mcjit native'; do "$d/bin/llvm-config" $args; done
"$d/bin/llvm-config" --link-static --libfiles core executionengine mcjit native > llvm-libfiles
for f in $(cat llvm-libfiles); do test -f "$f" || echo "missing: $f"; done
```

These commands exited 0 in the investigation: all four shared links succeeded,
no TEXTREL tags were printed, the listed `llvm-config` calls succeeded, and no
library path was missing. A non-matching `grep TEXTREL` itself exits 1 as
expected before the `echo`. The aarch64 config executable requires an aarch64
musl host; cross-architecture file/ELF inspection and cross-linking are not a
native execution proof.

The reference-only comparison script at
`origin/feat/bridge-llvmgraph101:qualification/llvm/compare.xsh` was run with
its companion `inputs.xsh` from scratch, using the local producer Git objects;
it exited 0 and reported the same zlib setting mismatch. From the worktree root:

```sh
export TMPDIR="$PWD/.work/tmp"
mkdir -p .work/tmp/qualification/llvm/qualification/llvm
git show origin/feat/bridge-llvmgraph101:qualification/llvm/compare.xsh > .work/tmp/qualification/llvm/compare.xsh
git show origin/feat/bridge-llvmgraph101:qualification/llvm/inputs.xsh > .work/tmp/qualification/llvm/qualification/llvm/inputs.xsh
xsh .work/tmp/qualification/llvm/compare.xsh -- /home/josh/repos/laputa-systems/llvm-prebuilt-musl > .work/tmp/compare-report.json
```

The script pins Laputa `2eb52f27f50355706a64640e84791835e6fd2e91`, and also
inspects a newer producer revision, so its source-text result is not the
artifact verdict above. It was not merged. For the actual pinned producer cache,
patch inventory and script, the corresponding commands are:

```sh
p=/home/josh/repos/laputa-systems/llvm-prebuilt-musl
r=dc0d9b96ab4c5ddb11e308303e0129a559f2235d
git -C "$p" show "$r":llvm-source.env
git -C "$p" show "$r":cmake/llvm-musl-distribution.cmake
git -C "$p" show "$r":scripts/build.sh
git -C "$p" ls-tree -r --name-only "$r" patches
git -C "$p" show "$r":patches/README.md
```

All exited 0. These inspect build instructions, not measured compiler invocations.

Full LLVM and Mesa builds, a cold comparison against installed `llvm-static`,
actual Mesa link/proof on both Linux musl targets, native aarch64 execution,
cross-host behavior, and macOS host behavior were not run. No runtime or
reproducibility claim follows from the archive inspection.
