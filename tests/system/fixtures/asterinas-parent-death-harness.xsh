##! Fixture harness that boots an Asterinas guest and waits to be killed.
use system.firecracker as firecracker

proc main(...argv: List[Str]) [fs, process, env, net, io, time, error] {
  assert argv.len() == 5, "expected kernel, initramfs, disk, run dir, and pid file"
  let boot = firecracker.firecracker_launch({
    kernel: fp"{argv[0]}",
    initramfs: fp"{argv[1]}",
    disk: fp"{argv[2]}",
    boot_args: "console=ttyS0 earlycon loglevel=error i8042.exist rdinit=/init trust_mode=barrier",
    run_dir: fp"{argv[3]}",
    vcpu_count: 2,
    memory_mib: 1024,
  })?
  fp"{argv[4]}".write_atomic(f"{boot.pid}\n")
  while true {
    time.sleep(60s)?
  }
}
