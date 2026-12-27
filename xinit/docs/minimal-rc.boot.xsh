#!/bin/xsh
for dir in [p"/proc", p"/sys", p"/run", p"/dev", p"/dev/pts", p"/dev/shm"] {
  if ! dir.exists() {
    dir.mkdir()
  }
}

let mount_proc = linux.mount(bytes.from_text("proc"), p"/proc", fstype: "proc", options: ["nosuid", "noexec", "nodev"])
let mount_sys = linux.mount(bytes.from_text("sys"), p"/sys", fstype: "sysfs", options: ["nosuid", "noexec", "nodev"])
let mount_run = linux.mount(bytes.from_text("run"), p"/run", fstype: "tmpfs", options: ["mode=0755", "nosuid", "nodev"])
let mount_dev = linux.mount(bytes.from_text("dev"), p"/dev", fstype: "devtmpfs", options: ["mode=0755", "nosuid"])

if "devpts" in p"/proc/filesystems".read_text()? {
  match linux.mount(bytes.from_text("devpts"), p"/dev/pts", fstype: "devpts", options: ["mode=0620", "gid=5", "nosuid", "noexec"]) {
    Ok(_) | Err(_) => {}
  }
}

let mount_shm = linux.mount(bytes.from_text("shm"), p"/dev/shm", fstype: "tmpfs", options: ["mode=1777", "nosuid", "nodev"])

if p"/etc/hostname".exists() {
  let hostname = p"/etc/hostname".read_text()?.trim()

  match unix.set_hostname(hostname) {
    Ok(_) | Err(_) => {}
  }
}

# When this script fails, PID 1 ends and the kernel panics, so a failing hook is only named.
proc run_hook(hook: Path) {
  return unless hook.is_file() ?? false
  if let Err(problem) = try { run $hook } { eprint --flush f"hook {hook} failed: {problem.message}" }
}

for hook in g"/usr/lib/init/rc.d/*.boot" { run_hook(hook) }
for hook in g"/etc/rc.d/*.boot" { run_hook(hook) }
