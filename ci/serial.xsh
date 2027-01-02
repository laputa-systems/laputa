##! Build the ARM64 serial profile from its planned sources and publish its complete bundle.
##!
##! A release is named by what the disk holds: the planned artifacts and overlay, the seed, the
##! kernel inputs and the program that writes the disk. `plan` prints `tag=NAME` for $GITHUB_OUTPUT,
##! or `tag=` when that release exists and there is nothing to build.
use ci.serial_release
use pm.generation
use pm.plan_json
use pm.types

const assets = ["qemu-serial.tar.xz", "pm-tree.tar.xz", "manifest.json", "inputs.lock"]

proc checksums(names: List[Str]) -> Result[Str, Error] {
  [f"{hash.sha256(fp"{name}")?.hex()}  {name}\n" for name in names].join("")
}

proc published(tag: Str) [process, error] -> Result[Bool, Error] {
  let release = run.capture --text gh release view $tag --json tagName
  release.status.ok
}

cli main() { fail "expected plan, build, pack or publish" }

cli main plan() {
  let xsh = p".out/host/aarch64/xsh"
  p"target".mkdir()
  run $xsh laputa.xsh -- plan qemu-serial > target/serial-plan.log
  let output = p"target/laputa/qemu-serial"
  let plan = plan_json.read(fp"{output}/build-plan.json")?
  guard plan.target == .Aarch64LinuxMusl else { fail "expected an ARM64 serial plan" }
  let files = [p".out/seed/aarch64/manifest.json", p"infra/asterinas/inputs.lock", p"system/image.xsh"]
  let tag = serial_release.release_tag(plan, generation.read_generation_plan(fp"{output}/generation-plan.json")?, files)?
  if published(tag) {
    eprint f"{tag} is already published"
    print "tag="
    return
  }
  print f"tag={tag}"
}

cli main build() {
  let xsh = p".out/host/aarch64/xsh"
  let plan = plan_json.read(p"target/laputa/qemu-serial/build-plan.json")?
  let packages = [node.name for node in plan.nodes]
  run $xsh pm.xsh -- sources fetch --repo . --target aarch64-linux-musl @packages
  let jobs = cpu.count()
  run $xsh laputa.xsh -- build qemu-serial --jobs $jobs
}

cli main pack() {
  cd (p"target/laputa/qemu-serial/current") {
    let expected = checksums(["build-plan.json", "generation.json", "vmlinuz", "disk.img"])?
    guard expected == p"SHA256SUMS".read_text()? else { fail "serial bundle checksum mismatch" }
  }
  p"dist".mkdir()
  run tar -C target/laputa/qemu-serial/current -cJf dist/qemu-serial.tar.xz .
  run tar -C .out/pm-tree -cJf dist/pm-tree.tar.xz .
  run cp .out/seed/aarch64/manifest.json infra/asterinas/inputs.lock dist/
  cd (p"dist") {
    p"SHA256SUMS".write(checksums(assets)?)
  }
}

cli main publish() {
  let commit = e"GITHUB_SHA"?
  let tag = e"SERIAL_TAG"?
  guard e"GITHUB_REF"? == "refs/heads/master" else { fail "publish only from master" }
  cd (p"dist") {
    let sums = checksums(assets)?
    guard sums == p"SHA256SUMS".read_text()? else { fail "serial release checksum mismatch" }
    let digest = hash.sha256(p"SHA256SUMS")?.hex()
    return when published(tag)
    let notes = f"ARM64 serial candidate from {commit}. SHA256SUMS digest {digest}."
    run gh release create $tag --target $commit --prerelease --notes $notes SHA256SUMS @assets
  }
}
