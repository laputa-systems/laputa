##! Fetch the pinned Asterinas, toolchain, Firecracker, XSH, seed, and package inputs. Usage: xsh infra/asterinas/fetch.xsh
use cancellable
use setup_inputs

proc reject(message: Str) [io, error] {
  io.write_stderr(f"asterinas-fetch: {message}\n")
  io.flush_stderr()
  exit 1
}

proc child_environment() [env, error] -> Result[Map[Str, Bytes], Error] {
  var cleaned: Map[Str, Bytes] = {}
  for {name, value} in env.entries()? {
    if name != b"XSH_BIN_DIR" and name != b"XSH_HOST" {
      cleaned[name.decode_lossy()] = value
    }
  }
  Ok(cleaned)
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  setup_inputs.checkout_kernel(repo_root)?

  var environment = child_environment()?
  setup_inputs.must(
    ["make", "-C", f"{repo_root}", "ARCH=x86_64", "host-xsh"],
    clear_environment: true,
    environment: environment,
  )
  let xsh_bin_dir = fp"{repo_root}/.out/host/x86_64"
  let xsh_path = xsh_bin_dir / "xsh"
  environment["XSH_MODULE_PATH"] = bytes.from_text(f"{repo_root}")
  let prepare_script = f"{repo_root}/infra/asterinas/prepare-xsh.xsh"
  let capture_root = fs.tempdir()?
  defer {
    match capture_root.close() {
      Ok(_) => {}
      Err(_) => {}
    }
  }
  let prepared_out = fp"{capture_root.host_path()?}/prepared"
  let prepared_code = cancellable.run_container(
    "",
    [f"{xsh_path}", prepare_script],
    stdout: prepared_out,
    clear_environment: true,
    environment: environment,
  )?
  exit prepared_code unless prepared_code == 0
  let prepared_text = if prepared_out.exists()? {
    prepared_out.read_bytes()?.decode_lossy()
  } else {
    ""
  }
  let text = setup_inputs.strip_newlines(prepared_text)
  let lines = text.split("\n")
  if lines.len() != 2 {
    reject("pinned XSH snapshot helper returned invalid output")
  }
  let xsh_root = lines[0]
  let make_args = [f"XSH_ROOT={xsh_root}", f"XSH_BIN_DIR={xsh_bin_dir}", "ARCH=x86_64"]

  environment["XSH_ROOT"] = bytes.from_text(xsh_root)
  environment["XSH_HOST"] = bytes.from_text(f"{xsh_path}")
  let original_path = env.get_or("PATH", "")?
  environment["PATH"] = bytes.from_text(f"{xsh_bin_dir}:{original_path}")
  let configured_cache = env.get_or("SOURCE_CACHE", "")?
  let source_cache = if configured_cache == "" { f"{repo_root}/.cache/sources" } else { configured_cache }
  environment["LAPUTA_SOURCE_CACHE"] = bytes.from_text(source_cache)

  let make_base = ["make", "-C", f"{repo_root}", @make_args]
  setup_inputs.must(make_base + ["fetch-seed"], clear_environment: true, environment: environment)
  setup_inputs.must(make_base + ["seed"], clear_environment: true, environment: environment)
  setup_inputs.must(
    [
      f"{xsh_path}", f"{repo_root}/pm.xsh", "--", "sources", "fetch", "--repo", f"{repo_root}",
      "--target", "x86_64-linux-musl", "llvm-toolchain",
    ],
    clear_environment: true,
    environment: environment,
  )
  setup_inputs.must(
    make_base + ["plan", "PKGS=baselayout xsh laputa-pm xinit"],
    clear_environment: true,
    environment: environment,
  )
  setup_inputs.must(
    [
      f"{xsh_path}", f"{repo_root}/infra/asterinas/fetch-plan-sources.xsh", "--",
      f"{repo_root}/.out/world/x86_64/plan.json",
    ],
    clear_environment: true,
    environment: environment,
  )
  setup_inputs.must(
    [f"{xsh_path}", f"{repo_root}/infra/asterinas/setup.xsh", "--", "fetch"],
    clear_environment: true,
    environment: environment,
  )

  print "Fetched the pinned Asterinas and Laputa build inputs."
}

main()
