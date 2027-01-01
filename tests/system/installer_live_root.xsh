##! The installer keeps its read-only media unchanged while its writable trees work.
use installer.payload

test test_installer_command_line_selects_read_only_root [error] {
  for arch in ["x86_64", "aarch64"] {
    let words = payload.payload_installer_kernel_cmdline(arch).words()
    assert "ro" in words
    assert "rw" not in words
    assert "rootflags=noload" in words
  }
}

test test_live_state_is_temporary_and_preserves_metadata [fs, process, error] { |ctx|
  let work = test.temp_dir(ctx, name: "installer-live")?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let fixture = work / "fixture.xsh"
  fixture.write("""use installer.live_root

let root = fp"{args[0]}/root"
root.mkdir()
linux.mount(b"root", root, fstype: "tmpfs")
for name in ["run", "etc", "home", "root", "var", "mnt", "tmp"] { (root / name).mkdir() }
(root / "etc/shadow").write("original", mode: 0o600)
(root / "etc/link").symlink(to: p"shadow")
(root / "tmp").chmod(0o1777)
linux.mount(b"", root, options: ["remount", "ro"])
linux.mount(b"run", root / "run", fstype: "tmpfs")
assert (root / "etc/shadow").write("rejected") is Err(_)
live_root.live_root_prepare(root, p"/bin/cp")
assert (root / "etc/shadow").read_text()? == "original"
assert (root / "etc/shadow").metadata()?.mode.bit_and(0o7777) == 0o600
assert (root / "etc/link").readlink()? == p"shadow"
assert (root / "tmp").metadata()?.mode.bit_and(0o7777) == 0o1777
(root / "etc/shadow").write("changed")
(root / "mnt/target").mkdir()
for name in ["etc", "home", "root", "var", "mnt", "tmp"] { linux.umount(root / name) }
assert (root / "etc/shadow").read_text()? == "original"
assert !(root / "mnt/target").exists()?
let incomplete = fp"{args[0]}/incomplete"
for name in ["run", "etc", "home", "root", "var", "mnt"] { (incomplete / name).mkdir() }
assert live_root.live_root_prepare(incomplete, p"/bin/cp") is Err(_)
(incomplete / "etc/new").write("lower")
assert !(incomplete / "run/laputa-live/etc/new").exists()?
""")
  let status = linux.run_in_namespaces(
    process.command_argv(ctx.xsh_bin, ["xsh", fixture, "--", work], fs.cwd()?, {XSH_MODULE_PATH: fs.cwd()?.display(), XSH_LINUX_REAL: "1"}),
    unshare: ["user", "mnt"], map_root_user: true, propagation: "private",
  )?
  assert status.ok, "read-only installer state failed"
}
