##! Installer argument failures stop before disk discovery or mutation.
use installer.host

const rejected = [
  {argv: ["--disk"], message: "--disk requires a device"},
  {argv: ["--disk", "--auto"], message: "--disk requires a device"},
  {argv: ["--first-boot", "--auto"], message: "--first-boot requires a file"},
  {argv: ["--profile"], message: "--profile requires server or desktop"},
  {argv: ["--profile", "--auto"], message: "--profile requires server or desktop"},
  {argv: ["--profile", "bad"], message: "invalid profile bad"},
  {argv: ["--profile", "server", "--profile", "desktop"], message: "--profile may only be passed once"},
  {argv: ["--unknown"], message: "unknown argument --unknown"},
]

test test_installer_rejects_invalid_arguments_before_inspecting_disks [fs, process, error] { |ctx|
  for input in rejected {
    let argv = input.argv
    let result = run.capture --text $ctx.xsh_bin installer/setup-laputa.xsh -- @argv
    assert result.status.exited_with(3), result.stderr
    assert "err: usage:" in result.stderr, result.stderr
    assert input.message in result.stderr, result.stderr
    assert result.stdout == "", result.stdout
    assert "Available disks:" not in result.stderr, result.stderr
  }
}

test test_installed_programs_resolve_every_import_from_their_own_library [fs, process, env, error] { |ctx|
  let rootfs = test.temp_dir(ctx, name: "installer-library")?
  host.install_installer_programs(p".", rootfs)
  # The nearest xsht-config.ini adds module roots, so without this one the checkout would supply a missing import.
  fp"{rootfs}/xsht-config.ini".write("")
  let library = fp"{rootfs}/usr/lib/laputa-installer"
  let xsh = ctx.xsh_bin

  for input in rejected {
    let argv = input.argv
    cd (library) {
      let result = run.capture --text env f"XSH_MODULE_PATH={library}" $xsh setup-laputa.xsh -- @argv
      assert result.status.exited_with(3), result.stderr
      assert input.message in result.stderr, result.stderr
      assert "Available disks:" not in result.stderr, result.stderr
    }
  }
}
