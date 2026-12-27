##! What a device refused is reported, on the kernel's own block layer.

test test_writes_a_device_refused_are_reported [fs, process, error] { |ctx|
  let scratch = test.temp_dir(ctx, name: "refused-writes")?
  let mount = fp"{scratch}/mount"
  mount.mkdir()
  let xsh = ctx.xsh_bin
  let stdout = fp"{scratch}/stdout"
  let stderr = fp"{scratch}/stderr"
  let argv = [xsh.display(), p"tests/system/fixtures/flush_refused_writes.xsh".display(), "--", mount.display(), xsh.display()]
  let command = process.command_argv(xsh, argv, p".", {}, b"", stdout, stderr, timeout: 60s)
  match linux.run_in_namespaces(command, unshare: ["mnt"], propagation: "private") {
    Ok(status) => {
      assert status.ok, stderr.read_text()?
      let said = stdout.read_text()?.lines()
      if said[0].starts_with("no loop device") {
        test.skip(said[0])
        return
      }
      assert said.len() == 2
      for line in said { assert "did not take everything that was written to it" in line, line }
    }
    Err(problem) => {
      guard problem.errno == 1 else { fail problem.message }
      test.skip(f"the kernel refuses a private mount namespace: {problem.message}")
    }
  }
}
