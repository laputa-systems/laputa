##! Administer one headless maintained VM over native SSH.

use system.build_store

const OPERATOR = "admin"

type Keys = {client: Path, fingerprint: Str, state_image: Path}

type Options = {root: Path, xsh: Str, bundle: Path, oxish_keygen: Str, hold: Int}

proc overlay_for(root: Path) -> Map[Str] {
  {XSH_MODULE_PATH: root.display(), TMPDIR: f"{root}/.work/tmp"}
}

proc free_port() [net, process, error] -> Result[Int, Error] {
  let constants = linux.net_constants()
  let probe = linux.socket(constants.AF_INET, constants.SOCK_STREAM.bit_or(constants.SOCK_CLOEXEC))?
  defer unix.close_fd(probe)
  linux.bind(probe, {family: "inet", address: "127.0.0.1", port: 0})
  linux.getsockname(probe)?.port
}

proc provision(options: Options, scratch: Path) [fs, process, env, error] -> Result[Keys, Error] {
  let root = options.root
  let client = fp"{scratch}/client"
  let made = run.capture --text ssh-keygen -q -t ed25519 -N "" -C remote-admin -f $client
  fail f"ssh-keygen failed: {made.stderr}" unless made.status.ok
  let staging = fp"{scratch}/state-staging"
  for name in ["etc", "home", "var"] {
    fp"{staging}/{name}".mkdir()
  }

  let base_etc = fp"{root}/packages/baselayout/files/rootfs/etc"
  for entry in fs.children(base_etc)? |> sort-by .name {
    continue when entry.name == "inittab"
    run cp -a $entry.path fp"{staging}/etc/{entry.name}"
  }

  let _ = fs.copy_file(fp"{root}/profiles/qemu-maintained/etc/inittab", fp"{staging}/etc/inittab", overwrite: true)?
  let _ = fs.copy_file(fp"{root}/packages/crabtables/nftables.conf", fp"{staging}/etc/nftables.conf", overwrite: true)?
  fp"{staging}/etc/network".mkdir()
  let _ = fs.copy_file(fp"{root}/packages/laputa-net/interfaces", fp"{staging}/etc/network/interfaces", overwrite: true)?
  fp"{staging}/var/lib/dhcpc".mkdir()
  fp"{staging}/var/lib/dhcpc".chmod(0o700)
  fp"{staging}/var/lib/laputa".mkdir()
  fp"{staging}/var/log".mkdir()
  fp"{staging}/format".write("laputa-maintained-state-1\n")

  let host_key = fp"{staging}/etc/oxish/host_ed25519_key"
  host_key.parent().mkdir()
  let keygen = options.oxish_keygen
  let host = run.capture --text $keygen -f $host_key -C laputa-host
  fail f"oxish-keygen failed: {host.stderr}" unless host.status.ok
  let listed = run.text $keygen -l -f $host_key
  let fingerprint = listed.words()[1]
  let public = fp"{client}.pub".read_text()?.trim()
  let state_image = fp"{scratch}/state.ext4"
  let xsh = options.xsh
  let state_fixture = fp"{root}/tests/integration/fixtures/remote-admin-state.xsh"
  let builder = fp"{root}/system/maintained_state_image.xsh"
  let mkfs = fp"{root}/packages/laputa-fs/files/mkfs.ext4.xsh"
  cd (root) {
    env (overlay_for(root)) {
      let _ = run.text $xsh $state_fixture -- $staging $OPERATOR $public
      let _ = run.text $xsh $builder -- $staging $state_image "268435456" $mkfs $xsh
    }
  }
  staging.remove()
  {client, fingerprint, state_image}
}

proc guest_argv(bundle: Path, state_image: Path, port: Int, console: Path) -> List[Str] {
  let cmdline = "earlyprintk=serial console=ttyS0 ignore_loglevel devtmpfs.mount=1 root=PARTUUID=33333333-3333-3333-3333-333333333333 rootfstype=ext4 rootwait rootdelay=2 rw init=/init loglevel=8 XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"
  [
    "qemu-system-x86_64",
    "-M",
    "q35,accel=kvm",
    "-cpu",
    "host",
    "-smp",
    "2",
    "-m",
    "1536M",
    "-kernel",
    f"{bundle}/vmlinuz",
    "-append",
    cmdline,
    "-drive",
    f"if=none,id=root,format=raw,file={bundle}/disk.img,snapshot=on",
    "-device",
    "virtio-blk-pci,drive=root",
    "-drive",
    f"if=none,id=state,format=raw,file={state_image}",
    "-device",
    "virtio-blk-pci,drive=state",
    "-netdev",
    f"user,id=net0,hostfwd=tcp:127.0.0.1:{port}-:22",
    "-device",
    "virtio-net-pci,netdev=net0",
    "-display",
    "none",
    "-serial",
    f"file:{console}",
    "-monitor",
    "none",
  ]
}

proc banner(port: Int) [net, process, error] -> Result[Bool, Error] {
  let constants = linux.net_constants()
  let probe = linux.socket(constants.AF_INET, constants.SOCK_STREAM.bit_or(constants.SOCK_CLOEXEC))?
  defer unix.close_fd(probe)
  linux.set_socket_timeout(probe, constants.SO_SNDTIMEO, 2000)
  linux.set_socket_timeout(probe, constants.SO_RCVTIMEO, 2000)
  linux.connect(probe, {family: "inet", address: "127.0.0.1", port})
  # oxish speaks only after reading the client's identification line.
  let _ = linux.sendto(probe, b"SSH-2.0-laputa-probe\r\n", flags: constants.MSG_NOSIGNAL)?
  linux.recvfrom(probe, 64)?.data.starts_with(b"SSH-2.0-")
}

proc wait_for_ssh(child: ProcessHandle, console: Path, port: Int) [fs, net, process, time, error] {
  let deadline = time.monotonic()? + 240000000000
  while time.monotonic()? < deadline {
    fail f"QEMU exited early; inspect {console}" when process.wait_timeout([child], 0ms)? != null
    if console.exists() {
      let panicked = ! regex.find_bytes("Kernel panic", console.read_bytes()?)?.is_empty()
      fail f"guest panicked; inspect {console}" when panicked
    }

    return when banner(port) ?? false
    time.sleep(1s)
  }

  fail f"guest SSH did not come up; inspect {console}"
}

proc administer(
  options: Options,
  scratch: Path,
  keys: Keys,
  port: Int,
  console: Path,
  child: ProcessHandle,
) [fs, net, process, env, time, error, io] {
  let root = options.root
  wait_for_ssh(child, console, port)
  if options.hold != 0 {
    print f"HOLD port={port} key={keys.client} fingerprint={keys.fingerprint}"
    time.sleep(time.seconds(options.hold))
  }

  let candidate = fp"{options.bundle}/vmlinuz"
  let big = fp"{scratch}/large-candidate.bin"
  big.write("")
  big.truncate(100663296)
  let xsh = options.xsh
  let fixture = fp"{root}/tests/integration/fixtures/remote-admin-drill.xsh"
  let {client, fingerprint, ..} = keys
  let result = cd (root) {
    env (overlay_for(root)) {
      run.capture --text --timeout=600s $xsh $fixture -- $root $port $client $fingerprint $OPERATOR $candidate $big
    }?
  }?
  io.write_stdout(result.stdout)
  io.write_stderr(result.stderr)
  fail f"drill failed; guest console: {console}" unless result.status.ok
  print "PASS: administered one headless Laputa VM over the native SSH client"
}

proc drill(options: Options, scratch: Path) [fs, net, process, env, time, error, io] {
  let keys = provision(options, scratch)?
  let port = free_port()?
  let console = fp"{scratch}/console.log"
  let child = spawn process.command_argv(
    "qemu-system-x86_64",
    guest_argv(options.bundle, keys.state_image, port, console),
    stdout: p"/dev/null",
    stderr: fp"{scratch}/qemu.log",
  )?
  let verdict = try {
    administer(options, scratch, keys, port, console, child)?
  }
  child.cancel(signal: "TERM", kill_after: 10s)
  verdict?
}

## --xsh is an xsh with the native ssh module; --oxish-keygen is the oxish-keygen of the oxish
## package; --hold keeps the guest running that many seconds before the drill.
proc main(...argv: List[Str]) [fs, net, process, env, time, error, io] {
  let parsed = cli.parse(
    argv,
    {
      xsh: {form: "--xsh PATH", default: ""},
      bundle: {form: "--bundle DIR", default: ""},
      oxish_keygen: {form: "--oxish-keygen PATH", default: ""},
      keep: {form: "--keep", default: false},
      hold: {form: "--hold SECONDS", kind: "Int", default: 0},
    },
    command: "remote_admin.xsh",
  )?
  let {xsh, bundle, oxish_keygen, keep, hold, ..} = parsed
  if xsh == "" or oxish_keygen == "" {
    eprint "usage: remote_admin.xsh --xsh PATH --oxish-keygen PATH [--bundle DIR] [--keep] [--hold SECONDS]"
    exit 2
  }

  let root = process.script_path()?.resolve()?.parent().parent().parent()
  let options: Options = Options(
    root:,
    xsh:,
    bundle: if bundle == "" {
      fp"{root}/target/laputa/qemu-maintained/current"
    } else {
      fp"{bundle}"
    },
    oxish_keygen:,
    hold:,
  )
  match try {
    let lease = build_store.lease_bundle(options.bundle)?
    defer {
      if let held = lease {
        let _ = build_store.release_build(held)
      }
    }
    let scratch = fp"{root}/.work/tmp/remote-admin.{process.current_pid()?}-{time.monotonic()?}"
    scratch.mkdir()
    defer {
      if ! keep { let _ = try { scratch.remove() } }
    }
    drill(options, scratch)?
  } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"remote_admin: {problem.message}"
      exit 1
    }
  }
}
