#!/bin/xsh --
##! Boots the real xinit as PID 1 in a disposable virtual machine and runs one
##! proof of service_guest.xsh there. It stages an initramfs with a static xsh,
##! xinit.xsh and the fixture, and boots a kernel the caller supplies under HVF or
##! KVM with Buildlib's `vm.xsh` (`vmlib/`, from `make host-xsh`).
##!
##! Run from the Laputa checkout root:
##!   service_vm_host.xsh --xsh PATH --kernel PATH [--proof run-as]
##! `--xsh` is a static Linux xsh for this host's architecture.

use vmlib.vm

error GuestProofError = Failed

proc stage(xsh: Path, scratch: Path) -> Result[Path] {
  let checkout = process.script_path()?.resolve()?.parent().parent().parent().parent()
  let root = fp"{scratch}/root"
  for directory in ["bin", "dev", "etc", "guest", "proc", "run", "sys", "tmp", "usr/bin", "var/log"] {
    fp"{root}/{directory}".mkdir()
  }
  fs.install(xsh, fp"{root}/bin/xsh", 0o755)
  fs.install(fp"{checkout}/xinit/xinit.xsh", fp"{root}/usr/bin/xinit", 0o755)
  let fixture = fp"{checkout}/xinit/tests/fixtures/service_guest.xsh"
  fs.install(fixture, fp"{root}/guest/service_guest.xsh", 0o755)
  fs.install(fixture, fp"{root}/init", 0o755)
  let packed = process.run(
    process.command_argv("/bin/sh", ["sh", "-c", "find . | cpio -o -H newc -R 0:0 2>/dev/null | gzip -1 >../initrd.gz"], root, timeout: 120s),
  )?
  fail "the initramfs could not be packed" unless packed.ok
  fp"{scratch}/initrd.gz"
}

proc prove(xsh: Path, kernel: Path, proof: Str, scratch: Path) {
  let initrd = stage(xsh, scratch)?
  let config = vm.qemu_config(vm.host_target()?)?
  let target = config.target
  let argv = [
    config.qemu.display(),
    "-machine", target.machine,
    @target.machine_args,
    "-cpu", target.cpu,
    "-smp", "2",
    "-m", "1024",
    "-nic", "none",
    "-display", "none",
    "-monitor", "none",
    "-serial", "stdio",
    "-no-reboot",
    "-kernel", kernel.display(),
    "-initrd", initrd.display(),
    "-append", f"console={target.console} rdinit=/init panic=-1 loglevel=3 xinit_proof={proof}",
  ]
  let guest = vm.start(config.qemu, argv, fp"{scratch}/console.log", fp"{scratch}/qemu.log")?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let failures = ["Kernel panic", "XINIT_GUEST_FAILED"]
  match vm.watch(guest, "XINIT_GUEST_OK", failures, started, started + 180000000000) {
    Ok(_) => {}
    Err(problem) => {
      time.sleep(200ms)
      return Err(GuestProofError.Failed(f"{problem.message}\n{vm.qemu_log_text(guest.console_log, guest.qemu_log)?}"))
    }
  }
  let exit = vm.wait_exit(guest, time.monotonic()? + 30000000000)?
  fail "the guest did not power itself off" unless exit.ok
  for line in guest.console_log.read_lines()? {
    print $line when line.starts_with("PASS ") or line.starts_with("XINIT_GUEST_")
  }
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, {
    xsh: {form: "--xsh PATH", kind: "Path", required: true},
    kernel: {form: "--kernel PATH", kind: "Path", required: true},
    proof: {form: "--proof NAME", default: "run-as"},
  })?
  tempdir scratch {
    prove(options.xsh, options.kernel, options.proof, scratch)
  }
}
