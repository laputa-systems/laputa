##! Prepare the Linux reference kernel and a byte-reproducible initramfs for a witness or baseline guest. Usage: xsh infra/asterinas/linux-reference.xsh -- LINUX_PACKAGE OUTPUT_DIR

proc refuse(message: Str, code: Int) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

proc main() [fs, process, env, io, error] {
  let argv = args
  if argv.len() != 2 {
    refuse("usage: linux-reference.xsh LINUX_PACKAGE OUTPUT_DIR", 2)
  }
  let linux_package = fp"{argv[0]}"
  let work = fp"{argv[1]}"
  if (linux_package.kind() ?? "") != "file" {
    refuse(f"qualification: Laputa Linux package is missing: {argv[0]}", 1)
  }
  for tool in ["cc", "cpio", "gzip", "tar"] {
    let found = process.which(tool) is Ok(_)
    refuse(f"qualification: missing {tool}", 1) unless found
  }

  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let initramfs = fp"{work}/initramfs"
  work.mkdir()
  initramfs.mkdir()
  for directory in ["dev", "newroot", "proc", "sys"] {
    fp"{initramfs}/{directory}".mkdir()
  }

  let kernel = fp"{work}/linux-kernel"
  let tar_status = process.run(process.command_argv(
    "tar",
    ["tar", "-xOzf", f"{linux_package}", "boot/vmlinuz"],
    stdout: kernel,
  ))?
  exit tar_status.shell_code()? unless tar_status.ok
  let kernel_size = if let Ok(entry) = kernel.metadata() { entry.size } else { 0 }
  refuse("qualification: Linux package has no kernel", 1) when kernel_size == 0

  let init = fp"{initramfs}/init"
  let cc_status = process.run(process.command_argv(
    "cc",
    [
      "cc", "-DLAPUTA_LINUX_REFERENCE", "-ffreestanding", "-fno-builtin", "-fno-pie",
      "-fno-stack-protector", "-mno-sse", "-mno-mmx", "-nostdlib", "-static", "-no-pie",
      "-Wno-unused-command-line-argument", "-O2", "-Wl,-e,_start", "-Wl,--build-id=none",
      f"{repo_root}/guest/asterinas/initramfs/init.c", "-o", f"{init}",
    ],
  ))?
  exit cc_status.shell_code()? unless cc_status.ok

  let initramfs_output = fp"{work}/linux-initramfs.cpio.gz"
  let listing = bytes.from_text(".\ndev\nnewroot\nproc\nsys\ninit\n")
  let initramfs_cwd = path.absolute(initramfs)?
  let output_absolute = path.absolute(initramfs_output)?
  let packed = cd (initramfs_cwd) {
    let status = run.status cpio -o -H newc < $listing 2> /dev/null | run gzip -n > $output_absolute
    status
  }?
  exit packed.shell_code()? unless packed.ok
}

main()
