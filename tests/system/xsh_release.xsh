##! The host tools are one published XSH release: infra/asterinas/inputs.lock names the commit, ci/xsh-release.sums holds the release's SHA256SUMS, and ci/xsh-release refuses what does not match.

proc pinned_commit() -> Result[Str, Error] {
  let pins = p"infra/asterinas/inputs.lock".read_lines()? |> where .starts_with("XSH_COMMIT=")
  assert pins.len() == 1, "inputs.lock must pin XSH_COMMIT once"
  pins[0][11..]
}

test test_the_sums_name_the_pinned_release_for_every_host [fs, error] {
  let commit = pinned_commit()?
  let rows = p"ci/xsh-release.sums".read_lines()? |> where . != ""
  let names = [row.words()[1] for row in rows]
  let expected = [f"xsh-release-{commit}-{triple}.tar.xz" for triple in ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]]
  let have = names |> sort
  let want = expected |> sort
  assert have == want, f"ci/xsh-release.sums names {have.join(" ")}; XSH_COMMIT={commit} needs {want.join(" ")}; run: sh ci/xsh-release pin {commit}"
  for row in rows {
    assert row.words()[0].byte_len() == 64, f"not a SHA-256: {row}"
  }
}

test test_a_download_that_differs_from_the_sums_installs_nothing [fs, process, error] { |ctx|
  let scratch = test.temp_dir(ctx, name: "xsh-release")?
  let bin = fp"{scratch}/bin"
  bin.mkdir()
  fp"{bin}/curl".write("#!/bin/sh\nwhile [ \"$#\" -gt 1 ]; do [ \"$1\" = --output ] && out=$2; shift; done\nprintf tampered > \"$out\"\n", mode: 0o755)
  let destination = fp"{scratch}/host"
  let stdout = fp"{scratch}/stdout"
  let stderr = fp"{scratch}/stderr"
  let command = process.command_argv(
    p"/bin/sh",
    [p"/bin/sh", p"ci/xsh-release", p"fetch", destination],
    p".",
    {PATH: f"{bin}:/usr/bin:/bin"},
    b"",
    stdout,
    stderr,
    timeout: 30s,
  )
  let status = process.run(command)?
  assert ! status.ok
  assert "has SHA-256" in stderr.read_text()?, stderr.read_text()?
  for tool in ["xsh", "xshi", "xsht", "xsh-release.stamp"] {
    assert ! fp"{destination}/{tool}".exists()?, f"{tool} was installed from a download the sums do not match"
  }
}

