##! Check the Aurora runtime ELF identity, dependencies and 16 KiB load geometry.
use pm.proof

const libraries = [
  p"usr/lib/libgallium-27.0.0-devel.so",
  p"usr/lib/libgbm.so.1",
  p"usr/lib/libEGL.so.1",
  p"usr/lib/libGLESv2.so.2",
  p"usr/lib/gbm/dri_gbm.so",
]

const allowed_needed = [
  "libc.so",
  "libm.so",
  "libpthread.so",
  "libdrm.so.2",
  "libgallium-27.0.0-devel.so",
  "libgbm.so.1",
  "libEGL.so.1",
  "libGLESv2.so.2",
]

proc main(root = p"/rootfs") [fs, process, env, error] {
  let readelf = proof.readelf_tool()?

  for rel in libraries {
    proof.target_elf(root, rel, "mesa-aurora")
    let path_value = fp"{root}/{rel}"
    let dynamic = run.text $readelf "-d" $path_value
    for line in dynamic.lines() {
      proof.ensure(! ("(RPATH)" in line) and ! ("(RUNPATH)" in line), "proof-mesa-aurora", f"{rel} embeds a search path")
      if "(NEEDED)" in line {
        let needed = line.split("[")[1].split("]")[0]
        proof.ensure(needed in allowed_needed, "proof-mesa-aurora", f"{rel} needs unexpected {needed}")
      }
    }
    for line in (run.text $readelf "-lW" $path_value).lines() {
      continue unless line.trim().starts_with("LOAD ")
      let fields = line.fields()
      proof.ensure(fields.len() >= 8, "proof-mesa-aurora", f"unexpected {rel} load header")
      let offset = fields[1].parse_int()?
      let address = fields[2].parse_int()?
      let alignment = fields[fields.len() - 1].parse_int()?
      proof.ensure(alignment >= 16384 and alignment % 16384 == 0, "proof-mesa-aurora", f"{rel} uses {alignment}-byte pages")
      proof.ensure(offset % alignment == address % alignment, "proof-mesa-aurora", f"{rel} has an unaligned load segment")
    }
  }

  proof.ensure(! fp"{root}/usr/lib/libasahi_noop_drm_shim.so".exists()?, "proof-mesa-aurora", "the test shim must not ship")
  print "mesa-aurora ok: ARM64 EGL/GLES/GBM with 16 KiB-compatible loads"
}
