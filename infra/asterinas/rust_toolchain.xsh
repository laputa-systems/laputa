##! The Rust nightly the pinned kernel names, installed from the archives `rust-toolchain.sums` pins and mounted into the Asterinas development image.
use setup_inputs

const NIGHTLY = rx"^nightly-([0-9]{4}-[0-9]{2}-[0-9]{2})$"
const PIN = rx"^[0-9a-f]{64}  https://"
const COMPILER = rx"\]  rustc version (.+)$"

type Pin = {sha256: Str, url: Str}

## The archives `sums` pins, refused unless every one belongs to the distribution date `channel` names.
export pure pinned_archives(sums: Str, channel: Str) -> Result[List[Pin], Error] {
  guard NIGHTLY.matches(channel) else {
    fail f"the kernel's Rust channel is not a dated nightly: {channel}"
  }
  let date = channel["nightly-".byte_len()..]
  var pins: List[Pin] = []
  for line in setup_inputs.split_lines(sums) {
    guard PIN.matches(line) else {
      fail f"infra/asterinas/rust-toolchain.sums has a line that is not SHA256  URL: {line}"
    }
    let url = line[66..]
    if ! url.starts_with(f"https://static.rust-lang.org/dist/{date}/") {
      fail f"the kernel names Rust {channel}, but infra/asterinas/rust-toolchain.sums pins {url}"
    }

    pins += [Pin(sha256: line[0..64], url:)]
  }

  if pins.is_empty() {
    fail "infra/asterinas/rust-toolchain.sums pins no archives"
  }

  Ok(pins)
}

pure toolchain_dir(cache_dir: Path, channel: Str) -> Path {
  cache_dir / f"toolchains/{channel}"
}

pure rustup_settings(cache_dir: Path, channel: Str) -> Path {
  cache_dir / f"toolchains/{channel}.settings.toml"
}

## The rustc versions the objects linked into a kernel name, as `rustc --version` prints them, from `readelf -p .comment` output.
export pure kernel_compilers(comment: Str) -> List[Str] {
  [f"rustc {COMPILER.captures(line)[1]}" for line in setup_inputs.split_lines(comment) if COMPILER.matches(line)]
}

## The `docker run` arguments that make the installed `channel` the image's Rust. The OSDK drops `RUSTUP_TOOLCHAIN` and builds the kernel outside the source tree, so `channel` must be the rustup default too.
export pure docker_args(cache_dir: Path, channel: Str) -> List[Str] {
  [
    "--mount",
    f"type=bind,src={toolchain_dir(cache_dir, channel)},dst=/root/.rustup/toolchains/{channel}-x86_64-unknown-linux-gnu,readonly",
    "--mount",
    f"type=bind,src={rustup_settings(cache_dir, channel)},dst=/root/.rustup/settings.toml,readonly",
    "--env",
    f"RUSTUP_TOOLCHAIN={channel}",
  ]
}

proc installed(cache_dir: Path, sums: Str, channel: Str) [fs, error] -> Result[Bool, Error] {
  setup_inputs.read_or_empty(toolchain_dir(cache_dir, channel) / "laputa.sums")? == setup_inputs.strip_newlines(sums)
}

## Install `channel` into `cache_dir` unless it is there from these `sums`, returning whether it was installed. Without `download`, a missing toolchain is an error.
export proc install(
  cache_dir: Path,
  sums: Str,
  channel: Str,
  scratch: Path,
  download: Bool,
) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  let pins = pinned_archives(sums, channel)?
  let settings = rustup_settings(cache_dir, channel)
  settings.parent().mkdir(parents: true)?
  setup_inputs.write_temp(settings, f"version = \"12\"\ndefault_toolchain = \"{channel}-x86_64-unknown-linux-gnu\"\n")
  return Ok(false) when installed(cache_dir, sums, channel)
  if ! download {
    fail f"Rust {channel} is not fetched; run make asterinas-fetch"
  }

  let target = toolchain_dir(cache_dir, channel)
  let staged = fs.temp_sibling(target)?
  staged.mkdir()
  defer {
    match staged.remove() {
      Ok(_) => {}
      Err(_) => {}
    }
  }
  for pin in pins {
    let archive = scratch / fp"{pin.url}".name()
    setup_inputs.must(
      [
        "curl",
        "--retry",
        "3",
        "--fail",
        "--location",
        "--silent",
        "--show-error",
        pin.url,
        "--output",
        f"{archive}",
      ],
    )
    let actual = setup_inputs.file_sha256(archive)?
    if actual != pin.sha256 {
      fail f"Rust archive checksum mismatch for {pin.url}: expected {pin.sha256}, found {actual}"
    }

    setup_inputs.must(["tar", "-xJf", f"{archive}", "-C", f"{staged}", "--strip-components=2"])
    archive.remove()
  }

  (staged / "laputa.sums").write(sums)
  if target.exists() {
    target.remove()
  }

  staged.rename(to: target)
  Ok(true)
}
