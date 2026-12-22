##! Boot an independently composed rescue root against clean, repairable and
##! unrecoverable detached volumes.
##!   xsh tests/integration/rescue_guest.xsh

use system.build_store

const payload = "laputa rescue payload\n"
const root_packages = ["baselayout", "musl", "xsh", "xinit", "e2fsprogs"]
const cmdline = "earlyprintk=serial console=ttyS0 ignore_loglevel devtmpfs.mount=1 root=/dev/vda rootfstype=ext4 ro rootwait rootdelay=2 init=/init loglevel=8 XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 XINIT_LOG_ROOT=/run/log TMPDIR=/run"
const inittab = "::sysinit:/usr/lib/init/rc.boot\n::once:/usr/bin/xsh /usr/lib/laputa/rescue-proof.xsh\n::restart:/usr/bin/xinit /etc/inittab\n"

enum RescueVolume { CleanVolume, RepairableVolume, UnrecoverableVolume }

type RescueCase = {name: Str, volume: RescueVolume, expected: Int}

const cases: List[RescueCase] = [
  {name: "clean", volume: CleanVolume, expected: 0},
  {name: "repaired", volume: RepairableVolume, expected: 1},
  {name: "unrecoverable", volume: UnrecoverableVolume, expected: 8},
]

type ArtifactRecord = {package_name: Str?, package_id: Str?}
type Candidate = {release: Int, payload: Path}
type PlanReply = {command: List[Str]}

proc repository() -> Result[Path] {
  path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
}

proc work_directory() -> Result[Path] {
  fp"{repository()?}/.work/rescue-guest"
}

proc run_fixture(args: List[Str]) -> Result[Str] {
  let root = repository()?
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir()
  let binary = fp"{root}/.out/host/x86_64/xsh"
  let argv = [f"{binary}", @args]
  let result = cd (root) { env ({XSH_MODULE_PATH: f"{root}", TMPDIR: f"{scratch}"}) { run.capture --text --timeout=60s @argv }? }?
  if !result.status.ok { fail result.stderr }
  result.stdout
}

proc packaged_payload(store: Path, name: Str) -> Result[Path] {
  var best: Candidate? = null
  for entry in fs.children(store, ordered: true)? {
    let metadata = fp"{entry.path}/artifact.json"
    continue when !metadata.exists()
    let record = json.read(metadata)?.require(ArtifactRecord)?
    continue when (record.package_name ?? "") != name
    let package_id = record.package_id ?? ""
    let parts = package_id.split("-")
    let candidate = Candidate(parts[-1] as Int, fp"{entry.path}/payload.tar.gz")
    if best == null {
      best = candidate
    } else if candidate.release >= best.release {
      best = candidate
    }
  }
  if best == null {
    fail f"no {name} artifact in {store}; build it with make build PKGS=e2fsprogs"
  }
  best.payload
}

proc compose_rescue_root(store: Path, image: Path) {
  let root = repository()?
  let staging = fp"{work_directory()?}/rescue-root"
  staging.remove()
  staging.mkdir()
  for name in root_packages {
    archive.extract(packaged_payload(store, name)?, staging, .Tar, compression: .Gzip, collision: .Replace, links: .Verbatim, modes: .Plain)
  }
  fp"{staging}/etc/inittab".write(inittab)
  let proof = fp"{staging}/usr/lib/laputa/rescue-proof.xsh"
  proof.parent().mkdir()
  fp"{root}/guest/rescue-proof.xsh".copy(to: proof, overwrite: true)
  proof.chmod(0o755)
  let decision = fp"{staging}/usr/lib/laputa/system/rescue.xsh"
  decision.parent().mkdir()
  fp"{root}/system/rescue.xsh".copy(to: decision, overwrite: true)
  image.remove()
  run /sbin/mke2fs "-q" "-F" "-t" ext4 "-d" $staging $image 256M
  staging.remove()
}

proc superblock_free_blocks(disk: Path) -> Result[Int] {
  bytes.unpack_le(bytes.read_at(disk, 1036, 4)?, 4)?
}

proc fixture_disk(disk: Path, volume: RescueVolume) -> Result[Int] {
  let staging = fp"{work_directory()?}/fixture-tree"
  staging.remove()
  staging.mkdir()
  fp"{staging}/payload".write(payload)
  disk.remove()
  run /sbin/mke2fs "-q" "-F" "-t" ext4 "-O" "^metadata_csum" "-d" $staging $disk 32M
  staging.remove()
  let free = superblock_free_blocks(disk)?
  match volume {
    CleanVolume => {}
    RepairableVolume => {
      let _ = bytes.write_at(disk, 1036, bytes.pack_le(free + 7, 4)?)?
    }
    UnrecoverableVolume => {
      let _ = bytes.write_at(disk, 1080, bytes.zero(2)?)?
    }
  }
  free
}

proc e2fsck(flags: List[Str], disk: Path) -> Result[Int] {
  let argv = ["/sbin/e2fsck", @flags, f"{disk}"]
  let status = process.run(process.command_argv(argv[0], argv, stdout: p"/dev/null", stderr: p"/dev/null"))?
  status.exit_code()?
}

proc host_check(disk: Path) -> Result[Int] {
  e2fsck(["-f", "-n"], disk)?
}

proc host_preen_refusal(disk: Path) -> Result[Int] {
  e2fsck(["-f", "-p"], disk)?
}

proc boot_argv(kernel: Path, image: Path, disk: Path, console: Path, expected: Int) -> Result[List[Str]] {
  let fixture = fp"{repository()?}/tests/integration/fixtures/rescue-drill.xsh"
  let plan = json.decode(run_fixture([f"{fixture}", "--", "plan", f"{image}", f"{disk}"])?)?.require(PlanReply)?.command
  var argv = [
    "qemu-system-x86_64", "-M", "q35,accel=kvm", "-cpu", "host", "-smp", "1", "-m", "512M",
    "-kernel", f"{kernel}", "-append", f"{cmdline} LAPUTA_RESCUE_EXPECT={expected}", "-nic", "none", "-no-reboot",
    @plan,
  ]
  var serial = -1
  for index in range(argv.len()) {
    if argv[index] == "-serial" {
      serial = index
      break
    }
  }
  if serial < 0 {
    fail "rescue plan has no -serial"
  }
  argv[serial + 1] = f"file:{console}"
  argv
}

proc wait_for(console: Path, needle: Str, seconds: Int) -> Result[Bytes] {
  let deadline = time.monotonic()? + seconds * 1000000000
  while time.monotonic()? < deadline {
    if console.exists() {
      let output = console.read_bytes()?
      for bad in ["Kernel panic", "LAPUTA_RESCUE_PROOF_FAILED"] {
        if bytes.from_text(bad) in output {
          fail f"rescue guest failed with {bad}; inspect {console}"
        }
      }
      return output when bytes.from_text(needle) in output
    }
    time.sleep(1s)
  }
  fail f"timed out waiting for ['{needle}']; inspect {console}"
}

proc rescue_case(kernel: Path, image: Path, item: RescueCase) {
  let work = work_directory()?
  let disk = fp"{work}/detached-{item.name}.img"
  let free = fixture_disk(disk, item.volume)?
  let before = host_check(disk)?
  let console = fp"{work}/rescue-{item.name}.log"
  console.remove()
  let argv = boot_argv(kernel, image, disk, console, item.expected)?
  let guest = spawn process.command_argv(argv[0], argv, cwd: repository()?, stdout: p"/dev/null", stderr: fp"{work}/rescue-{item.name}.qemu.log")?
  let outcome = wait_for(console, f"LAPUTA_RESCUE_PROOF_OK status {item.expected}", 240)
  guest.cancel(signal: "KILL")
  let output = outcome?
  assert bytes.from_text("LAPUTA_RESCUE_ISOLATED") in output, "the rescue guest did not report isolation"
  assert bytes.from_text(f"LAPUTA_RESCUE_CLASS {item.name}\n") in output or bytes.from_text(f"LAPUTA_RESCUE_CLASS {item.name}\r\n") in output, f"guest did not classify the volume as {item.name}"
  let after = host_check(disk)?
  let recovered = bytes.from_text(f"LAPUTA_RESCUE_PAYLOAD {bytes.from_text(payload).sha256().hex()}")
  match item.volume {
    CleanVolume => {
      assert before == 0 and after == 0, f"({before}, {after})"
      assert recovered in output, "the rescue guest did not read the payload"
    }
    RepairableVolume => {
      assert after == 0, f"({before}, {after})"
      assert superblock_free_blocks(disk)? == free, "the superblock free-block count was not repaired"
      assert recovered in output, "the rescue guest did not read the payload"
    }
    UnrecoverableVolume => {
      assert host_preen_refusal(disk)? == 8, "the damaged superblock changed"
      assert bytes.from_text("LAPUTA_RESCUE_PAYLOAD") not in output, "an unrecoverable volume yielded its payload"
    }
  }
  print f"PASS rescue: {item.name} (e2fsck {item.expected})"
}

proc drill() {
  let root = repository()?
  let store = if let Ok(value) = e"LAPUTA_ARTIFACT_STORE" {
    fp"{value}"
  } else {
    fp"{root}/.out/artifacts/x86_64/v2/sha256"
  }
  let kernel = if let Ok(value) = e"LAPUTA_RESCUE_KERNEL" {
    fp"{value}"
  } else {
    fp"{root}/target/laputa/qemu-maintained/current/vmlinuz"
  }
  let lease = build_store.lease_path(kernel)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let work = work_directory()?
  work.remove()
  work.mkdir()
  let image = fp"{work}/rescue-root.ext4"
  compose_rescue_root(store, image)
  for item in cases {
    rescue_case(kernel, image, item)
  }
}

proc main() {
  if let Err(problem) = try { drill()? } {
    eprint $problem.message
    exit 1
  }
}
