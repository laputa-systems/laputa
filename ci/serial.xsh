##! Build the ARM64 serial profile from its planned sources and publish its complete bundle.
use pm.plan_json
use pm.types

const assets = ["qemu-serial.tar.xz", "pm-tree.tar.xz", "manifest.json", "inputs.lock"]

proc checksums(names: List[Str]) -> Result[Str, Error] {
  [f"{hash.sha256(fp"{name}")?.hex()}  {name}\n" for name in names].join("")
}

proc build() {
  let xsh = p".out/host/aarch64/xsh"
  run $xsh laputa.xsh -- plan qemu-serial
  let plan = plan_json.read(p"target/laputa/qemu-serial/build-plan.json")?
  guard plan.target == .Aarch64LinuxMusl else { fail "expected an ARM64 serial plan" }
  let packages = [node.name for node in plan.nodes]
  run $xsh pm.xsh -- sources fetch --repo . --target aarch64-linux-musl @packages
  let threads = run.text nproc
  let jobs = threads.trim()
  run $xsh laputa.xsh -- build qemu-serial --jobs $jobs
}

proc pack() {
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

proc publish() {
  let commit = e"GITHUB_SHA"?
  guard e"GITHUB_REF"? == "refs/heads/master" else { fail "publish only from master" }
  cd (p"dist") {
    let sums = checksums(assets)?
    guard sums == p"SHA256SUMS".read_text()? else { fail "serial release checksum mismatch" }
    let digest = hash.sha256(p"SHA256SUMS")?.hex()
    let tag = f"gen-qemu-serial-{digest}"
    let prior = run.status gh release view $tag --json tagName
    return when prior.ok
    let notes = f"ARM64 serial candidate from {commit}. SHA256SUMS digest {digest}."
    run gh release create $tag --target $commit --prerelease --notes $notes SHA256SUMS @assets
  }
}

proc main(mode: Str) {
  match mode {
    "build" => build()
    "pack" => pack()
    "publish" => publish()
    else => { fail "expected build, pack or publish" }
  }
}
