##! Build the maintained image as the disk Google Cloud imports: a sparse
##! GNU-format disk.tar.gz whose one member is disk.raw, a whole number of GiB.
##!   xsh tests/integration/cloud_image.xsh -- --key PUBLIC_KEY --output DIR
##!
##! A cloud VM has one disk and no launcher, so the generation's root, a loader
##! for UEFI firmware and the writable state share it. The state holds the
##! operator `laputa` with the given SSH public key; the VM makes its own host
##! key at first boot. The last line is the archive's size and digests as JSON.
use guest_drill
use maintained_guest
use system.efi
use system.first_boot
use system.image

## The operator account the image provisions.
export const OPERATOR = "laputa"
## The archive's one member, which Google Cloud requires by this name.
export const DISK = "disk.raw"
## The archive's file name below the output directory.
export const ARCHIVE = "disk.tar.gz"

const HOSTNAME = "laputa-cloud"
const IDENTITY_WORDS = "LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"

proc build_state(drill: guest_drill.Drill, work: Path, key: Str) [fs, process, env, error] -> Result[Path] {
  let staging = fp"{work}/state-staging"
  guest_drill.stage_base(
    drill,
    staging,
    [
      {path: "var/lib/dhcpc", mode: 0o700},
      {path: "var/lib/laputa", mode: 0o755},
      {path: "var/log", mode: 0o755},
    ],
  )
  maintained_guest.maintained_guest_seed_trust_store(staging)
  first_boot.apply(
    staging,
    f"hostname {HOSTNAME}\noperator {OPERATOR}\nauthorized-key {key}\nnetwork dhcp\ntailscale no\nidentity new\n",
  )
  let state = fp"{work}/state.ext4"
  guest_drill.build_state_image(drill, staging, state)
  Ok(state)
}

proc build_esp(drill: guest_drill.Drill, work: Path) [fs, process, error] -> Result[Path] {
  let loader = fp"{work}/bootx64.efi"
  let esp = fp"{work}/esp.img"
  let stub = fp"{drill.bundle}/stubx64.efi".read_bytes()?
  let kernel = fp"{drill.bundle}/vmlinuz".read_bytes()?
  loader.write(efi.efi_bundle(stub, kernel, f"{image.image_root_cmdline()} {IDENTITY_WORDS}")?)
  let tools = fp"{drill.root}/packages/laputa-fs/files"
  efi.efi_write_esp({xsh: drill.xsh, mkfs_vfat: fp"{tools}/mkfs.vfat.xsh", fat_put: fp"{tools}/fat-put.xsh"}, loader, esp)
  Ok(esp)
}

proc pack(work: Path, archive: Path) [fs, process, error] {
  let version = run.text tar --version
  fail "tar is not GNU tar, which the import format needs" unless "GNU tar" in version
  atomically replace archive as temporary {
    run tar --format=oldgnu --owner=0 --group=0 --mtime=1970-01-01 -C $work -Sczf $temporary $DISK
    fs.fsync(temporary)
  }
}

proc build(drill: guest_drill.Drill, key: Str, output: Path) [fs, process, env, time, error] {
  output.mkdir()
  let work = guest_drill.scratch_dir(drill, "cloud-image.")?
  defer work.remove()
  let rootfs = fp"{work}/rootfs.ext4"
  let disk = fp"{work}/{DISK}"
  image.extract_root_partition(fp"{drill.bundle}/disk.img", rootfs)
  image.write_disk(rootfs, disk, esp: build_esp(drill, work)?, state: build_state(drill, work, key)?, size_unit: 1GiB)
  let archive = fp"{output}/{ARCHIVE}"
  pack(work, archive)
  let summary = {
    archive: archive.display(),
    bytes: archive.metadata()?.size,
    md5: hash.digest_file(archive, "md5")?.base64(),
    sha256: hash.digest_file(archive, "sha256")?.hex(),
    disk_bytes: disk.metadata()?.size,
  }
  print (json.encode(summary)?)
}

proc main(...argv: List[Str]) {
  let options = cli.parse(
    argv,
    {
      ...guest_drill.DRILL_OPTIONS,
      key: {form: "--key PATH", kind: "Path", default: p""},
      output: {form: "--output DIR", kind: "Path", default: p""},
    },
    command: "cloud_image.xsh",
  )?
  fail "usage: cloud_image.xsh -- --key PUBLIC_KEY --output DIR" when options.key == p"" or options.output == p""
  let drill = guest_drill.drill_tools(options.xsh, options.core, options.bundle, p"", options.keep)?
  build(drill, options.key.read_text()?.trim(), path.absolute(options.output)?)
}
