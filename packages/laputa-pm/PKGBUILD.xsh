##! XSH module `PKGBUILD` package and build operations.
## Package recipe export.
export const name = "laputa-pm"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Exported declaration `ver`.
export const ver = "1"

## Exported declaration `rel`.
export const rel = "16"

## Exported declaration `deps`.
export let deps = []

## The build installs PM sources and an XSH wrapper; both need `xsh` at runtime.
export const runtime_only_deps = ["xsh"]

## Exported declaration `mkdeps_host`.
export let mkdeps_host = []

## Exported declaration `upstream_sources`.
## The package manager is an explicit repository input. The executor stages
## this declared root through XSH_PM_REPOSITORY_ROOT before the recipe is
## isolated, so package builds never depend on `../../` traversal.
export const upstream_sources = [
  {
    source: p"repository/pm.xsh",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"repository/pm => pm",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"repository/vmlib/c_build.xsh => vmlib",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"repository/vmlib/confined_task.xsh => vmlib",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"repository/trust.xsh",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
  {
    source: p"repository/trust => trust",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "SKIP",
      },
    ],
  },
]

## Exported declaration `filetree`.
## PM's module set changes as PM evolves, so the modules ship as one tree.
## Buildlib's C build module, which recipes import, and the runner of its confined tasks come from the release `ci/vm-module.lock` pins.
## The trust command rides along: its entrypoint and modules are ordinary
## files under the same library root.
export const filetree = [
  {path: p"usr/bin/pm", kind: "file"},
  {path: p"usr/lib/pm/pm.xsh", kind: "file"},
  {path: p"usr/lib/pm/pm", kind: "tree"},
  {path: p"usr/lib/pm/vmlib/c_build.xsh", kind: "file"},
  {path: p"usr/lib/pm/vmlib/confined_task.xsh", kind: "file"},
  {path: p"usr/bin/trust", kind: "file"},
  {path: p"usr/lib/pm/trust.xsh", kind: "file"},
  {path: p"usr/lib/pm/trust", kind: "tree"},
]

## Exported declaration `build`.
export proc build(dest: Path) [fs, error] {
  fs.install(p"pm.xsh", fp"{dest}/usr/lib/pm/pm.xsh", 0o644, parents: true, overwrite: true)
  let _ = fs.copy_tree(p"pm", fp"{dest}/usr/lib/pm/pm", parents: true, overwrite: true)?
  fs.install(p"vmlib/c_build.xsh", fp"{dest}/usr/lib/pm/vmlib/c_build.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"vmlib/confined_task.xsh", fp"{dest}/usr/lib/pm/vmlib/confined_task.xsh", 0o644, parents: true, overwrite: true)
  fs.install(p"trust.xsh", fp"{dest}/usr/lib/pm/trust.xsh", 0o644, parents: true, overwrite: true)
  let _ = fs.copy_tree(p"trust", fp"{dest}/usr/lib/pm/trust", parents: true, overwrite: true)?
  fp"{dest}/usr/bin".mkdir()

  fp"{dest}/usr/bin/pm".write(
    """#!/bin/xsh
error WrapperError = Failed(message: Str)

proc main(...argv: List[Str]) [process, env, error] {
  let forwarded = ["/bin/xsh", "/usr/lib/pm/pm.xsh", "--"].extend(argv)
  let status = process.run(
    process.command_argv(
      p"/bin/xsh",
      forwarded,
      p"/",
      {XSH_MODULE_PATH: "/usr/lib/pm"},
    ),
  )?

  if ! status.ok {
    if status.exited() {
      exit status.exit_code()?
    }

    return Err(WrapperError.Failed("pm command was signaled"))
  }
}

main(@args)?
""",
    mode: 0o755,
  )

  fp"{dest}/usr/bin/trust".write(
    """#!/bin/xsh
error WrapperError = Failed(message: Str)

proc main(...argv: List[Str]) [process, env, error] {
  let forwarded = ["/bin/xsh", "/usr/lib/pm/trust.xsh", "--"].extend(argv)
  let status = process.run(
    process.command_argv(
      p"/bin/xsh",
      forwarded,
      p"/",
      {XSH_MODULE_PATH: "/usr/lib/pm"},
    ),
  )?

  if ! status.ok {
    if status.exited() {
      exit status.exit_code()?
    }

    return Err(WrapperError.Failed("trust command was signaled"))
  }
}

main(@args)?
""",
    mode: 0o755,
  )
}
