##! Write one host file into an ext2 guest root image through debugfs in the Asterinas tools container, read it back and fail unless the bytes match. Usage: xsh infra/asterinas/inject-guest-file.xsh -- ROOT_IMAGE HOST_FILE GUEST_PATH TOOLS_IMAGE
use cancellable

proc refuse(message: Str, code: Int) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

proc debugfs_argv(root_image: Path, host_file: Path, commands: Path, tools_image: Str, extra: List[Str]) -> List[Str] {
  [
    "docker", "run", "--rm", "--pull", "never", "--platform", "linux/amd64", "--network", "none",
    "--entrypoint", "/sbin/debugfs",
    "--mount", f"type=bind,src={root_image.parent()},dst=/image",
    "--mount", f"type=bind,src={host_file},dst=/injected,readonly",
    "--mount", f"type=bind,src={commands},dst=/commands,readonly",
    tools_image,
    @extra,
    f"/image/{root_image.basename()}",
  ]
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let argv = args
  if argv.len() != 4 {
    refuse("usage: inject-guest-file.xsh ROOT_IMAGE HOST_FILE GUEST_PATH TOOLS_IMAGE", 2)
  }
  let root_resolved = fp"{argv[0]}".resolve_lenient()
  if root_resolved is Err(_) {
    refuse(f"inject-guest-file: cannot resolve {argv[0]}", 1)
  }
  let root_image = root_resolved ?? p"/"
  let host_resolved = fp"{argv[1]}".resolve_lenient()
  if host_resolved is Err(_) {
    refuse(f"inject-guest-file: cannot resolve {argv[1]}", 1)
  }
  let host_file = host_resolved ?? p"/"
  let raw_guest = argv[2]
  let guest_path = if raw_guest.starts_with("/") { raw_guest[1..raw_guest.byte_len()] } else { raw_guest }
  let guest = fp"{guest_path}"
  let guest_directory = f"{guest.dirname()}"
  let guest_name = guest.basename()
  let tools_image = argv[3]

  let writable = fs.access(root_image, write: true) ?? false
  if (root_image.kind() ?? "") != "file" or !writable {
    refuse(f"inject-guest-file: root image is not writable: {root_image}", 1)
  }
  let host_size = if let Ok(entry) = host_file.metadata() { entry.size } else { 0 }
  if host_size == 0 {
    refuse(f"inject-guest-file: file is empty: {host_file}", 1)
  }

  let commands_root = fs.tempdir()?
  let commands = commands_root.host_path()?
  fp"{commands}/write".write(f"mkdir {guest_directory}\ncd {guest_directory}\nwrite /injected {guest_name}\n")

  let write_argv = debugfs_argv(root_image, host_file, commands, tools_image, ["-w", "-f", "/commands/write"])
  let write_status = cancellable.run_container("", write_argv, stdout: p"/dev/null")?
  exit write_status unless write_status == 0

  let readback = fp"{commands}/readback"
  let read_argv = debugfs_argv(root_image, host_file, commands, tools_image, ["-R", f"cat {guest_path}"])
  let _ = cancellable.run_container("", read_argv, stdout: readback, stderr: p"/dev/null")?

  let readback_bytes = if let Ok(value) = readback.read_bytes() { value } else { bytes.from_text("") }
  let host_bytes = if let Ok(value) = host_file.read_bytes() { value } else { bytes.from_text("") }
  if readback_bytes != host_bytes {
    refuse(f"inject-guest-file: {guest_path} did not reach the root image", 1)
  }
}

main()
