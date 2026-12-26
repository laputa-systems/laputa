##! The boot's step that mounts what `/etc/fstab` lists.

test test_the_boot_waits_for_a_missing_disk_but_not_for_a_missing_fstab [fs, process, env, error] { |ctx|
  let work = test.temp_dir(ctx, name: "boot-fstab")?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let out = fp"{work}/out"
  let err = fp"{work}/err"
  let status = linux.run_in_namespaces(
    process.command_argv(
      ctx.xsh_bin,
      ["xsh", p"tests/system/fixtures/boot_fstab.xsh".resolve()?, "--", work],
      fs.cwd()?,
      {XSH_MODULE_PATH: fs.cwd()?.display(), PATH: e"PATH"?},
      stdout: out,
      stderr: err,
    ),
    unshare: ["user", "mnt"],
    map_root_user: true,
    propagation: "private",
  )?
  assert status.ok, err.read_text()?

  let gone = fp"{work}/gone"
  let said = err.read_lines()?
  assert said[..4] == ["case none", "case empty", "case gone", "waiting up to 1 seconds for a disk that /etc/fstab lists"]
  assert said.len() == 5 and said[4].starts_with("NOT MOUNTED: "), said.join("\n")
  let took = [line.split(" ")[1].parse_int()? for line in out.read_lines()?]
  assert took[0] < 500 and took[1] < 500 and took[2] >= 1000, out.read_text()?
}
