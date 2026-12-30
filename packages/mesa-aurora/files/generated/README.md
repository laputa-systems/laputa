# Aurora Mesa generated sources

`mesa-aurora-27.0.0-generated-1.tar.xz` and
`mesa-aurora-27.0.0-generated-2.tar.xz` hold the build outputs that the
pinned Aurora Mesa 27.0.0 source produces with Python, GNU bison, GNU flex,
`mesa_clc`, `vtn_bindgen2` and `asahi_clc` for the configuration in
`PKGBUILD.xsh` (`mesa_options`). Laputa's build world has no Python. The set
is split into two archives to keep each committed file below the repository's
size limit.

`OUTPUTS` lists the archived paths relative to Meson's build directory. Each
archive has one top-level directory, `mesa-aurora-27.0.0-generated-1/` or
`mesa-aurora-27.0.0-generated-2/`, which PM strips when staging the archives as
`generated/` and `generated2/`. The recipe removes the corresponding generator
edges and stages these outputs before Ninja runs; it rejects an output whose
edge disappeared.

## Regenerating

Use the pinned source archive with the two patches in `files/` applied in
an Alpine host environment that has Python 3 with Mako, PyYAML and
packaging, Meson, Ninja, GNU bison, GNU flex, Clang with its C++ headers,
LLVM and libdrm development files. Configure with the options in
`mesa_options`, except use the default `auto` CLC options so the host
generators are built, then run:

```sh
ninja -C build $(cat OUTPUTS)
```

Configure with the CLC options from `mesa_options` and a temporary PATH
holding the host-built `mesa_clc`, `vtn_bindgen2` and `asahi_clc`; its
generator output set must equal this `OUTPUTS` list and every output must
be byte-identical to the run above. Pack the outputs in sorted order with
zero mtimes and owners and a single top directory per archive, split the
paths between the two archives, then update both archive SHA-256 values in
`PKGBUILD.xsh`.
