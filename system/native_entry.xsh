##! Make the private view of a native build and run its command there. Runs as the root of new namespaces.
use system.native

proc bind(root: Path, mount: native.NativeMount) {
  let target = fp"{root}/{mount.target}"
  let source_path = if mount.source.starts_with("/") { fp"{mount.source}" } else { fp"{root}/{mount.source}" }
  let source = source_path.resolve()?
  let meta = source.metadata()?
  target.parent().mkdir(parents: true)
  if ! target.exists()? {
    if meta.kind == "dir" {
      target.mkdir()
    } else {
      target.write("")
    }
  }
  linux.mount(bytes.from_text(source.display()), target, options: ["rbind"])
}

# An overlay without an upper layer is read-only, and it needs two lower ones.
proc mount_read_only(source: Str, empty: Path, target: Path) {
  guard ":" not in source and "," not in source and "\\" not in source else { fail f"an overlay cannot name {source}" }
  empty.mkdir()
  target.mkdir(parents: true)
  linux.mount(b"checkout", target, fstype: "overlay", options: [f"lowerdir={source}:{empty}", "nosuid", "nodev"])
}

proc main(file: Path) [fs, process, error] {
  let request = json.read(file)?.require(native.NativeRequest)?
  let root = fp"{request.root}"
  root.mkdir()
  linux.mount(b"view", root, fstype: "tmpfs", options: ["mode=0755", "nosuid", "nodev"])
  for link in [{name: "bin", target: "usr/bin"}, {name: "sbin", target: "usr/bin"}, {name: "lib", target: "usr/lib"}, {name: "lib64", target: "usr/lib"}] {
    fp"{root}/{link.name}".symlink(to: fp"{link.target}")
  }
  mount_read_only(request.checkout, fp"{root}/empty", fp"{root}{request.cwd}")
  for mount in request.mounts {
    bind(root, mount)
  }
  fp"{root}/var".mkdir()
  fp"{root}/var/tmp".symlink(to: p"/tmp")

  let old = fp"{root}/old"
  old.mkdir()
  linux.pivot_root(root, old)
  linux.umount(p"/old", lazy: true)

  let environment = {name: bytes.from_text(text) for {key: name, value: text} in request.environment}
  let status = process.run(process.command_argv(request.argv[0], request.argv, fp"{request.cwd}", environment, env_clear: true))?
  exit status.shell_code()?
}
