##! Fetch the pinned Asterinas, toolchain, Firecracker, XSH, seed, and package inputs. Usage: xsh infra/asterinas/fetch.xsh
use cancellable
use setup_inputs

proc reject(message: Str) [io, error] {
  io.write_stderr(f"asterinas-fetch: {message}\n")
  io.flush_stderr()
  exit 1
}

pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }
  text[0..end]
}

proc must(argv: List[Str]) [process, io, time, error] {
  let status = cancellable.run_container("", argv)?
  exit status unless status == 0
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  setup_inputs.checkout_kernel(repo_root)?

  must(["make", "-C", f"{repo_root}", "ARCH=x86_64", "host-xsh"])
  let xsh_bin_dir = fp"{repo_root}/.out/host/x86_64"
  let xsh_path = xsh_bin_dir / "xsh"
  e"XSH_MODULE_PATH" = f"{repo_root}"
  let prepare_script = f"{repo_root}/infra/asterinas/prepare-xsh.xsh"
  let prepared = run.capture --text $xsh_path $prepare_script
  if prepared.stderr != "" {
    io.write_stderr(prepared.stderr)
    io.flush_stderr()
  }
  if !prepared.status.ok {
    exit prepared.status.shell_code()?
  }
  let text = strip_newlines(prepared.stdout)
  let lines = text.split("\n")
  if lines.len() != 2 {
    reject("pinned XSH snapshot helper returned invalid output")
  }
  let xsh_root = lines[0]
  let make_args = [f"XSH_ROOT={xsh_root}", f"XSH_BIN_DIR={xsh_bin_dir}", "ARCH=x86_64"]

  e"XSH_ROOT" = xsh_root
  e"XSH_HOST" = f"{xsh_path}"
  e"PATH" = f"{xsh_bin_dir}:{env.get_or("PATH", "")?}"
  let configured_cache = env.get_or("SOURCE_CACHE", "")?
  let source_cache = if configured_cache == "" { f"{repo_root}/.cache/sources" } else { configured_cache }
  e"LAPUTA_SOURCE_CACHE" = source_cache

  let make_base = ["make", "-C", f"{repo_root}", @make_args]
  must(make_base + ["fetch-seed"])
  must(make_base + ["seed"])
  must([
    f"{xsh_path}", f"{repo_root}/pm.xsh", "--", "sources", "fetch", "--repo", f"{repo_root}",
    "--target", "x86_64-linux-musl", "llvm-toolchain",
  ])
  must(make_base + ["plan", "PKGS=baselayout xsh laputa-pm xinit"])
  must([
    f"{xsh_path}", f"{repo_root}/infra/asterinas/fetch-plan-sources.xsh", "--",
    f"{repo_root}/.out/world/x86_64/plan.json",
  ])
  must([f"{xsh_path}", f"{repo_root}/infra/asterinas/setup.xsh", "--", "fetch"])

  print "Fetched the pinned Asterinas and Laputa build inputs."
}

main()
