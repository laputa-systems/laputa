##! Checks the installed compiler and binary-tool wrappers as standalone XSH programs.
use packages.llvm-toolchain.PKGBUILD as llvm_recipe

proc wrapper_checker() -> Result[Path] {
  let configured = e"XSH_HOST" ?? ""
  let runner = if configured != "" { fp"{configured}" } else { process.which("xsh")? }
  fp"{runner.parent()}/xsht"
}

test installed_llvm_wrappers_pass_the_language_checker [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "llvm wrappers")?
  llvm_recipe.install_wrappers(root)
  let checker = wrapper_checker()?

  for wrapper in fs.files(fp"{root}/usr/bin")? {
    let checked = run.capture --text $checker "check" ${wrapper.path}
    assert checked.status.ok, f"{wrapper.name} is invalid XSH:\n{checked.stderr}"
  }
}

proc wrapper_output(runner: Path, wrapper: Path, argv: List[Str]) -> Result[Str] {
  let result = run.capture --text $runner $wrapper -- @argv
  assert result.status.ok, result.stderr
  result.stdout
}

test arm64_linux_userspace_links_align_relro [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "llvm link arguments")?
  llvm_recipe.install_wrappers(root)
  let wrapper = fp"{root}/usr/bin/cc"
  let source = wrapper.read_text()?
  wrapper.write(source.replace("/usr/lib/llvm23/bin/clang", with: "/bin/echo"))
  let runner = fp"{wrapper_checker()?.parent()}/xsh"
  let flag = "-Wl,-z,common-page-size=16384"
  let arm = wrapper_output(runner, wrapper, ["--target=aarch64-linux-musl", "main.o"])?
  assert flag in arm, arm
  let shared = wrapper_output(runner, wrapper, ["-target", "aarch64-linux-musl", "-shared", "main.o"])?
  assert flag in shared, shared
  let named = wrapper_output(runner, wrapper, ["--target=aarch64-linux-musl", "common-page-size.o"])?
  assert flag in named, named
  let max = wrapper_output(runner, wrapper, ["--target=aarch64-linux-musl", "-Wl,-z,max-page-size=65536", "main.o"])?
  assert flag in max, max
  let explicit = wrapper_output(runner, wrapper, ["--target=aarch64-linux-musl", "main.o", "-Wl,-z,common-page-size=4096"])?
  assert flag not in explicit, explicit
  assert "-Wl,-z,common-page-size=4096" in explicit, explicit
  for argv in [
    ["--target=x86_64-linux-musl", "main.o"],
    ["--target=aarch64-none-elf", "main.o"],
    ["--target=aarch64-linux-musl", "-c", "main.c"],
    ["--target=aarch64-linux-musl", "-nostdlib", "main.o"],
    ["--target=aarch64-linux-musl", "-ffreestanding", "main.o"],
    ["--target=aarch64-linux-musl", "-r", "main.o"],
    ["--target=aarch64-linux-musl", "-Wl,-r", "main.o"],
    ["--target=aarch64-linux-musl", "-Wl,-z,max-page-size=4096", "main.o"],
    ["--target=aarch64-linux-musl", "-Xlinker", "-z", "-Xlinker", "common-page-size=4096", "main.o"],
  ] {
    let output = wrapper_output(runner, wrapper, argv)?
    assert flag not in output, output
  }
}
