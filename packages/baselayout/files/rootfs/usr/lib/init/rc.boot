#!/bin/xsh
for dir in [p"/proc", p"/sys", p"/run", p"/dev"] {
  dir.mkdir()
}

let mount_proc = linux.mount(b"proc", p"/proc", fstype: "proc", options: ["nosuid", "noexec", "nodev"])
let mount_sys = linux.mount(b"sys", p"/sys", fstype: "sysfs", options: ["nosuid", "noexec", "nodev"])
let mount_run = linux.mount(b"run", p"/run", fstype: "tmpfs", options: ["mode=0755", "nosuid", "nodev"])
let mount_dev = linux.mount(b"dev", p"/dev", fstype: "devtmpfs", options: ["mode=0755", "nosuid"])

# The syslog receiver may write only its own directory, so its socket is there.
let _ = p"/dev/log".symlink(to: p"/run/syslog/log")

# xinit gives each service a cgroup here. Without the mount it says so and falls back to process groups.
if p"/sys/fs/cgroup".exists() {
  let _ = linux.mount(b"cgroup2", p"/sys/fs/cgroup", fstype: "cgroup2", options: ["nosuid", "noexec", "nodev"])
}

for dir in [p"/dev/pts", p"/dev/shm"] {
  dir.mkdir()
}

let proc_filesystems = p"/proc/filesystems".read_text()?

if "devpts" in proc_filesystems {
  let _ = linux.mount(
    b"devpts",
    p"/dev/pts",
    fstype: "devpts",
    options: ["mode=0620", "gid=5", "ptmxmode=0666", "nosuid", "noexec"],
  )

  if p"/dev/pts/ptmx".exists() and ! p"/dev/ptmx".exists() {
    match p"/dev/ptmx".symlink(to: p"pts/ptmx") {
      Ok(_) | Err(_) => {}
    }
  }
}

if ! p"/dev/ptmx".exists() {
  let _ = linux.mknod(p"/dev/ptmx", "char", 5, 2)
}

let mount_shm = linux.mount(b"shm", p"/dev/shm", fstype: "tmpfs", options: ["mode=1777", "nosuid", "nodev"])

if ! p"/dev/fd".exists() {
  p"/dev/fd".symlink(to: p"/proc/self/fd")
}

if ! p"/dev/stdin".exists() {
  p"/dev/stdin".symlink(to: p"fd/0")
}

if ! p"/dev/stdout".exists() {
  p"/dev/stdout".symlink(to: p"fd/1")
}

if ! p"/dev/stderr".exists() {
  p"/dev/stderr".symlink(to: p"fd/2")
}

for hook in g"/usr/lib/init/rc.early.d/*.boot" {
  if hook.is_file() {
    run $hook
  }
}

if ! p"/usr/lib/xinit/services/devices.xsh".exists() {
  let _ = run.status /bin/xsh /usr/lib/laputa-devices/devices.xsh "--" scan standard
}

# What /etc/fstab lists. A line that fails is named on the console and holds up neither the others nor the boot.
proc mount_fstab(seconds: Int) [fs, process, time, error] {
  let deadline = time.monotonic()? + seconds * 1000000000
  var waited = false
  loop {
    var missing = false
    let failures = collect {
      for result in [linux.mount_all(), linux.swapon_all()] {
        if let Err(problem) = result {
          missing = missing or problem is NotFound
          for line in problem.message.lines() { yield line }
        }
      }
    }
    # A disk can show up some time after its driver, so a missing one is looked for again.
    if missing and time.monotonic()? < deadline {
      if ! waited { eprint --flush f"waiting up to {seconds} seconds for a disk that /etc/fstab lists" }
      waited = true
      time.sleep(250ms)
      continue
    }
    for failure in failures { eprint --flush f"NOT MOUNTED: {failure}" }
    return
  }
}

let _ = mount_fstab(10)

if p"/proc/sys/net/ipv4/conf/lo".exists() {
  let _ = linux.link_up("lo")
}

if p"/etc/xsh-boot-epoch-ms".exists() {
  if let Ok(epoch_ms) = p"/etc/xsh-boot-epoch-ms".read_text()?.trim().parse_int() {
    let _ = linux.set_system_clock(epoch_ms)
  }
} else {
  if let Ok(epoch_ms) = linux.hwclock() {
    let _ = linux.set_system_clock(epoch_ms)
  }
}

if p"/etc/hostname".exists() {
  let hostname = p"/etc/hostname".read_text()?.trim()
  let _ = unix.set_hostname(hostname)
}

let sysctl_result = linux.sysctl_load_dirs(
  [p"/run/sysctl.d", p"/etc/sysctl.d", p"/usr/lib/sysctl.d"],
  fallback: p"/etc/sysctl.conf",
)

proc require_safe_terminal_policy() [fs, process, error] {
  let tiocsti = linux.sysctl_get("dev.tty.legacy_tiocsti")?
  if tiocsti.trim() != "0" {
    fail "refusing user sessions: dev.tty.legacy_tiocsti must be 0"
  }
}

if p"/usr/bin/doas".exists() {
  sysctl_result?
  require_safe_terminal_policy()
}

for hook in g"/usr/lib/init/rc.d/*.boot" {
  if hook.is_file() {
    run $hook
  }
}

for hook in g"/etc/rc.d/*.boot" {
  if hook.is_file() {
    run $hook
  }
}
