##! Build the full native qualification fixture, an 8 GiB ext2 root from an immutable test image, a clean XSH checkout and its verification products. Usage: xsh infra/asterinas/build-native-fixture.xsh -- XSH_CHECKOUT XSH_PRODUCTS TEST_IMAGE_ID OUTPUT_DIR
use cancellable
use xsh_source

const IMAGE_ID = rx"^sha256:[0-9a-f]{64}$"
const PRODUCTS = ["xsh", "xsht", "xshi", "xsh-test-helper"]
type ImageConfig = {Env: List[Str]}
type ImageInfo = {Config: ImageConfig}
const MOLD = p"/usr/local/bin/mold"

proc refuse(message: Str, code: Int) [io, error] {
  eprint $message
  exit code
}

proc must(argv: List[Str]) [process, error] {
  let out = run.status @argv
  cancellable.checkpoint()?
  exit out.shell_code()? unless out.ok
}

proc capture_uninterrupted(argv: List[Str]) [process, io, error] -> Result[Str, Error] {
  let out = run.capture --text @argv
  if !out.status.ok {
    cancellable.checkpoint()?
    io.write_stderr(out.stderr)?
    exit out.status.shell_code()?
  }
  out.stdout
}

proc capture_text(argv: List[Str]) [process, io, error] -> Result[Str, Error] {
  let text = capture_uninterrupted(argv)?
  cancellable.checkpoint()?
  text
}

proc export_image(image: Str, archive: Path) [process, io, error] {
  let container = capture_uninterrupted(["docker", "create", "--entrypoint", "/bin/true", image])?.trim()
  defer { run.status docker rm $container > /dev/null }
  cancellable.checkpoint()?
  must(["docker", "export", "--output", f"{archive}", container])?
}

proc is_executable(path: Path) [fs, error] -> Result[Bool, Error] {
  path.exists()? and path.executable()?
}

proc sha256(path: Path) [fs, error] -> Result[Str, Error] {
  hash.digest_file(path, "sha256")?.hex()
}

cli main(xsh_checkout: Path, xsh_products: Path, test_image: Str, output_dir: Path) [fs, process, env, io, time, error] {
  cancellable.install()?
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let source = xsh_checkout.resolve()?
  let products = xsh_products.resolve()?
  output_dir.parent().mkdir(parents: true)?
  let output = fp"{output_dir.parent().resolve()?}/{output_dir.name()}"
  refuse("native fixture requires an immutable Docker image ID", 2) unless IMAGE_ID.matches(test_image)
  refuse(f"native fixture output already exists: {output}", 2) when output.exists()?
  let dirty = capture_text(["git", "-C", f"{source}", "status", "--porcelain=v1", "--untracked-files=all"])?
  refuse("native fixture requires a clean XSH checkout", 2) unless dirty == ""
  let commit = capture_text(["git", "-C", f"{source}", "rev-parse", "HEAD"])?.trim()
  for product in PRODUCTS {
    refuse(f"native fixture product missing: {product}", 2) unless is_executable(fp"{products}/{product}")?
  }
  refuse("native fixture requires the qualified mold linker", 2) unless is_executable(MOLD)? and fp"{source}/dev/musl-linker.sh".kind()? == "file"
  let stage = fs.temp_sibling(output)?
  stage.mkdir()?
  stage.chmod(0o700)?

  must(["git", "init", "--quiet", f"{stage}/source"])?
  must(["git", "-C", f"{stage}/source", "fetch", "--quiet", "--depth=1", f"{source}", commit])?
  must(["git", "-C", f"{stage}/source", "checkout", "--quiet", "--detach", "FETCH_HEAD"])?
  let inspected = capture_text(["docker", "image", "inspect", test_image])?
  let image_env = json.decode(inspected)?.require(List[ImageInfo])?
  fp"{stage}/image.env".write([f"{line}\n" for line in image_env[0].Config.Env].join(""))?
  export_image(test_image, fp"{stage}/image.tar")?

  fp"{repo_root}/infra/asterinas/native-fixture-root.xsh".copy(to: fp"{stage}/build-root.xsh")?
  let builder = f"laputa-native-fixture-build-{process.current_pid()?}"
  let identity = unix.id()?
  let uid = f"{identity.uid}"
  let gid = f"{identity.gid}"
  let self_xsh = applet.current_exe()?.resolve()?
  let status = cancellable.run_container(builder, [
    "docker", "run", "--name", builder, "--rm", "--init", "--network", "none", "--cpus=2", "--memory=4g", "--memory-swap=4g",
    "--env", f"HOST_UID={uid}", "--env", f"HOST_GID={gid}",
    "--mount", f"type=bind,src={stage},dst=/stage",
    "--mount", f"type=bind,src={repo_root}/guest/asterinas/native/init.sh,dst=/inputs/init,readonly",
    "--mount", f"type=bind,src={products},dst=/inputs/products,readonly",
    "--mount", f"type=bind,src={source}/dev/musl-linker.sh,dst=/inputs/linker,readonly",
    "--mount", "type=bind,src=/usr/local/bin/mold,dst=/inputs/mold,readonly",
    "--mount", f"type=bind,src={self_xsh},dst=/inputs/xsh,readonly",
    "--entrypoint", "/inputs/xsh", test_image, "/stage/build-root.xsh",
  ])?
  exit status unless status == 0
  let root = fp"{stage}/root.ext2"
  refuse("native fixture builder produced no root image", 1) unless root.exists()? and root.metadata()?.size > 0

  var hashes: Map[Str, Str] = {}
  for product in PRODUCTS {
    hashes[product] = sha256(fp"{products}/{product}")?
  }
  let fixture = json.encode({
    format: "xsh-native-fixture-1",
    image: test_image,
    xsh_commit: commit,
    root_sha256: sha256(root)?,
    init_sha256: sha256(fp"{repo_root}/guest/asterinas/native/init.sh")?,
    products: hashes,
    uid: 1000,
    gid: 1000,
    jobs: 1,
  }, pretty: true, field_order: ["format", "image", "xsh_commit", "root_sha256", "init_sha256", "products", "uid", "gid", "jobs"])?
  fp"{stage}/fixture.json".write(fixture + "\n")?
  fp"{stage}/source".remove()?
  root.chmod(xsh_source.read_only(root.metadata()?.mode % 0o10000))?
  stage.rename(to: output)?
  print f"native fixture: {output}"
}
