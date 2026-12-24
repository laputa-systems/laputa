##! The pure parts of `run-ktest.xsh`: the OSDK test container command line and what its output means.
use rust_toolchain

const ANSI = rx"\x1b\[[0-9;]*m"
const NIGHTLY = rx"nightly-[0-9-]+"
const SHOWN = rx"^test |test result|ktest runner|panicked"
const FAILED = rx"^test result: FAILED"
const PASSED = rx"^test result: ok\. [1-9][0-9]* passed; 0 failed"

## The nightly toolchain a `rust-toolchain.toml` names, when it names one.
export pure toolchain(text: Str) -> Str? {
  let found = NIGHTLY.find(text)
  if found.is_empty() { null } else { found[0].text }
}

## The `docker` arguments that run `osdk test` for `crate_dir` in the Asterinas development image.
export pure docker_args(source_dir: Path, cache_dir: Path, crate_dir: Str, dev_image: Str, toolchain: Str, jobs: Str, osdk_version: Str) -> List[Str] {
  [
    "run", "--rm", "--pull", "never", "--platform", "linux/amd64", "--network", "none", "--device", "/dev/kvm",
    "--mount", f"type=bind,src={source_dir},dst=/src/asterinas",
    "--mount", f"type=bind,src={cache_dir},dst=/work/asterinas",
    "--mount", f"type=bind,src={source_dir}/.cargo/config.toml,dst=/work/asterinas/cargo/config.toml,readonly",
    "--workdir", f"/src/asterinas/{crate_dir}",
    "--env", "CARGO_HOME=/work/asterinas/cargo", "--env", "CARGO_TARGET_DIR=/work/asterinas/target-ktest",
    "--env", "CARGO_NET_OFFLINE=true", "--env", "KACHE_RUSTC_PATH_NORMALIZE=0", "--env", f"CARGO_BUILD_JOBS={jobs}",
    @rust_toolchain.docker_args(cache_dir, toolchain), "--env", "VDSO_LIBRARY_DIR=/root/linux_vdso",
    "--env", "CONSOLE=ttyS0", "--env", "MEM=2G", "--env", "SMP=2", "--env", "ENABLE_KVM=1",
    "--entrypoint", f"/work/asterinas/osdk/{osdk_version}/bin/cargo-osdk", dev_image,
    "osdk", "test", "--target-arch=x86_64",
  ]
}

pure plain_lines(output: Str) -> List[Str] {
  ANSI.replace(output, with: "").replace("\r", with: "").split("\n")
}

## The lines of the container's output that report a test, a result, the runner or a panic.
export pure summary(output: Str) -> List[Str] {
  [line for line in plain_lines(output) if SHOWN.matches(line)]
}

## True when the container exited 0, no result line says FAILED, and one says some tests passed and none failed.
export pure passed(status: Int, output: Str) -> Bool {
  let lines = plain_lines(output)
  let failed = [line for line in lines if FAILED.matches(line)]
  let ok = [line for line in lines if PASSED.matches(line)]
  status == 0 and failed.is_empty() and !ok.is_empty()
}

## The last `count` lines of `output`, as `tail -n` prints them.
export pure tail(output: Str, count: Int) -> Str {
  let ended = output.ends_with("\n")
  let lines = output.split("\n")
  let kept = if ended { lines[0..lines.len() - 1] } else { lines }
  let last = if kept.len() > count { kept[kept.len() - count..] } else { kept }
  last.join("\n") + (if ended { "\n" } else { "" })
}
