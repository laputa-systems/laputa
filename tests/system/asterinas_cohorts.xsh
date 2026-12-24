##! The XSH ports of qualify-cohort and storage-cohort: argument contracts, backend ordering, transcript comparison, guest outcomes, storage classifications, cancellation and cleanup against stubs and fake host tools.

const INFRA = "infra/asterinas"

type Ran = {code: Int, out: Str, err: Str}

proc overlay(root: Path, extra: Map[Str, Str]) -> Result[Map[Str, Bytes], Error] {
  var merged: Map[Str, Bytes] = {
    PATH: bytes.from_text(f"{root}/bin:{env.get_or("PATH", "/usr/bin:/bin")?}"),
    XSH_MODULE_PATH: bytes.from_text(f"{root}"),
  }
  for {key, value} in extra {
    merged[key] = bytes.from_text(value)
  }

  merged
}

proc run_script(
  ctx: TestContext,
  root: Path,
  script: Path,
  arguments: List[Str],
  extra: Map[Str, Str],
) -> Result[Ran, Error] {
  let out = fp"{root}/test.stdout"
  let err = fp"{root}/test.stderr"
  let command = process.command_argv(
    f"{ctx.xsh_bin}",
    [f"{ctx.xsh_bin}", f"{script}", "--", @arguments],
    cwd: root,
    env: overlay(root, extra)?,
    stdout: out,
    stderr: err,
    timeout: 60s,
  )
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

proc copy_infra(root: Path, names: List[Str]) {
  fp"{root}/{INFRA}".mkdir()
  for name in names {
    fp"{INFRA}/{name}".copy(to: fp"{root}/{INFRA}/{name}", overwrite: true)
  }
}

proc write_script(path: Path, body: Str) {
  path.write(body, mode: 0o755)
}

proc wait_for_text(path: Path) -> Result[Str, Error] {
  for _ in range(400) {
    if let Ok(text) = path.read_text() {
      let trimmed = text.trim()
      return trimmed when trimmed != ""
    }

    time.sleep(25ms)
  }

  test.fail(f"{path} never appeared")
  ""
}

proc wait_gone(pid: Str) -> Result[Bool, Error] {
  for _ in range(400) {
    guard fp"/proc/{pid}".exists() else { return true }
    time.sleep(25ms)
  }

  false
}

proc reset_tmp(root: Path) {
  let tmp = fp"{root}/.work/tmp"
  tmp.mkdir()
  for child in fs.children(tmp)? {
    child.path.remove()
  }
}

proc tmp_glob(root: Path, pattern: Str) [fs, error] -> Result[List[Path], Error] {
  fp"{root}/.work/tmp".glob(pattern)
}

const RUN_WITNESS_STUB = r"""##! Cohort fixture stub for run-witness.
proc append_line(path: Path, line: Str) [fs, process, net, error] {
  let fd = unix.open_fd(path, write: true, flags: ["append"])?
  let _ = unix.write_fd(fd, bytes.from_text(line))?
  unix.close_fd(fd)?
}

proc write_console(result: Path, side: Str) [fs, process, env, error] {
  let mode = env.get_or("COHORT_STUB", "quick")?
  var lines = [
    "\x1b[32mDEV_BEGIN\x1b[0m\r",
    "DEV_DONE",
    "NET_state_ADDR eth0 ipv4 192.0.2.2/24",
    f"NET_state_ADDR eth0 inet6 ::{side}",
    "SSH_OK exec-login",
    "noise line",
  ]
  if mode == "differ" {
    lines += [f"DEV_EXTRA {side}", f"NET_EXTRA {side}"]
  }
  if mode == "empty" {
    lines = ["noise only"]
  }
  (result / "console.log").write(lines.join("\n") + "\n")?
}

proc main() [fs, process, env, io, net, time, error] {
  let side = args[0]
  let source = args[1]
  let result = fp"{args[2]}"
  if !fp"{source}".exists()? {
    io.write_stderr(f"run-witness: cannot resolve {source}\n")?
    io.flush_stderr()
    exit 1
  }
  let trace = env.get_or("COHORT_TRACE", "")?
  if trace != "" {
    append_line(fp"{trace}", f"{side} start\n")?
  }
  let mode = env.get_or("COHORT_STUB", "quick")?
  let pids = env.get_or("COHORT_PIDS", "")?
  if mode == "quick" or mode == "differ" or mode == "empty" {
    write_console(result, side)?
    time.sleep(20ms)?
  } else if mode == "hold" {
    append_line(fp"{pids}", f"{process.current_pid()?}\n")?
    time.sleep(300s)?
  } else if mode == "stubborn" {
    process.set_signal_action("TERM", "ignore")?
    process.set_signal_action("INT", "ignore")?
    append_line(fp"{pids}", f"{process.current_pid()?}\n")?
    while true {
      time.sleep(1s)?
    }
  } else if mode == "fail" {
    for n in range(1, 26) {
      io.write_stderr(f"stub witness line {n}\n")?
    }
    io.write_stderr("stub witness failed\n")?
    io.flush_stderr()
    exit 1
  } else if mode == "timeout" {
    for n in range(1, 26) {
      io.write_stderr(f"stub witness timeout line {n}\n")?
    }
    io.flush_stderr()
    exit 124
  }
  if trace != "" {
    append_line(fp"{trace}", f"{side} end\n")?
  }
}

main()?
"""

const RUN_GUEST_CASE_STUB = r"""##! Cohort fixture stub for run-guest-case.
proc append_line(path: Path, line: Str) [fs, process, net, error] {
  let fd = unix.open_fd(path, write: true, flags: ["append"])?
  let _ = unix.write_fd(fd, bytes.from_text(line))?
  unix.close_fd(fd)?
}

proc write_console(result: Path, side: Str) [fs, process, env, error] {
  let mode = env.get_or("COHORT_STUB", "quick")?
  var lines = [
    "\x1b[32mDEV_BEGIN\x1b[0m\r",
    "DEV_DONE",
    "NET_state_ADDR eth0 ipv4 192.0.2.2/24",
    f"NET_state_ADDR eth0 inet6 ::{side}",
    "SSH_OK exec-login",
    "noise line",
  ]
  if mode == "differ" {
    lines += [f"DEV_EXTRA {side}", f"NET_EXTRA {side}"]
  }
  if mode == "empty" {
    lines = ["noise only"]
  }
  (result / "console.log").write(lines.join("\n") + "\n")?
}

proc main() [fs, process, env, io, net, time, error] {
  let side = args[0]
  let mode_name = args[2]
  let result = fp"{args[3]}"
  let trace = env.get_or("COHORT_TRACE", "")?
  let net_trace = env.get_or("COHORT_NET_TRACE", "")?
  let network = env.get_or("LAPUTA_GUEST_NETWORK", "")?
  if trace != "" {
    append_line(fp"{trace}", f"{side} start\n")?
  }
  if net_trace != "" {
    append_line(fp"{net_trace}", f"{side} {mode_name} net={network}\n")?
  }
  let mode = env.get_or("COHORT_STUB", "quick")?
  let pids = env.get_or("COHORT_PIDS", "")?
  if mode_name in ["missing", "root-allowed", "groups-dropped", "window-frozen"] {
    let marker = match mode_name {
      "missing" => "DEV_EVENT_MISSING name=missing"
      "root-allowed" => "SSH_CHECK_FAILED root-account-refused: detail"
      "groups-dropped" => "SSH_CHECK_FAILED exec-identity: detail"
      else => "SSH_CHECK_FAILED pty-window-change: detail"
    }
    if mode == "missing-pass" {
      (result / "console.log").write(f"{marker}\n")?
      exit 0
    }
    if mode == "no-marker" {
      (result / "console.log").write("SSH_CHECK_FAILED exec-login: detail\n")?
    } else {
      (result / "console.log").write(f"{marker}\n")?
    }
    io.write_stderr("stub guest failure\n")?
    io.flush_stderr()
    exit 1
  }
  if mode == "quick" or mode == "differ" or mode == "empty" {
    write_console(result, side)?
    time.sleep(20ms)?
  } else if mode == "hold" {
    append_line(fp"{pids}", f"{process.current_pid()?}\n")?
    time.sleep(300s)?
  } else if mode == "stubborn" {
    process.set_signal_action("TERM", "ignore")?
    process.set_signal_action("INT", "ignore")?
    append_line(fp"{pids}", f"{process.current_pid()?}\n")?
    while true {
      time.sleep(1s)?
    }
  } else if mode == "fail" {
    for n in range(1, 26) {
      io.write_stderr(f"stub guest line {n}\n")?
    }
    io.write_stderr("stub guest failed\n")?
    io.flush_stderr()
    exit 1
  } else if mode == "timeout" {
    io.write_stderr("stub guest timed out\n")?
    io.flush_stderr()
    exit 124
  }
  if trace != "" {
    append_line(fp"{trace}", f"{side} end\n")?
  }
}

main()?
"""

proc cohort_root(ctx: TestContext) [fs, process, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "cohorts")?
  copy_infra(root, ["qualify-cohort.xsh", "cancellable.xsh", "cpu_budget.xsh", "storage-cohort.xsh"])
  fp"{root}/bin".mkdir()
  fp"{root}/.work/tmp".mkdir()
  fp"{root}/.out/host/x86_64".mkdir()
  fp"{root}/.out/host/x86_64/xsh".symlink(to: ctx.xsh_bin)
  fp"{root}/.out/asterinas-firecracker/builds/fake".mkdir()
  fp"{root}/.out/asterinas-firecracker/current".symlink(to: p"builds/fake")
  fp"{root}/asterinas/test/initramfs/src/regression".mkdir()
  fp"{root}/asterinas/DOCKER_IMAGE_VERSION".write("0.19.0\n")
  for name in ["device", "clock", "network-state", "dhcp", "ssh-login"] {
    fp"{root}/guest/asterinas/{name}".mkdir()
  }

  for path in [
    "device/block_uevent",
    "device/kmsg",
    "fs/sync/writeback",
    "time/clock_adjust",
    "time/leap_status",
    "time/settimeofday_step",
    "time/realtime_step",
    "network/udp_ancillary",
    "network/rtnl_route_dump",
    "network/link_state",
    "network/addr_config",
    "network/route_config",
    "network/route_types",
    "network/route_lookup",
    "network/rtnl_ack",
    "network/rtnl_notify",
    "network/packet_bind",
    "network/packet_receive",
    "network/packet_send",
    "network/packet_options",
    "fs/procfs/proc_boot_id",
    "network/udp_device",
  ] {
    let file = fp"{root}/asterinas/test/initramfs/src/regression/{path}.c"
    file.parent().mkdir()
    file.write("int main(void) { return 0; }\n")
  }

  write_script(fp"{root}/{INFRA}/run-witness.xsh", RUN_WITNESS_STUB)
  write_script(fp"{root}/{INFRA}/run-guest-case.xsh", RUN_GUEST_CASE_STUB)
  root
}

test test_qualify_cohort_validates_arguments_cases_and_backends [fs, process, env, error] { |ctx|
  let root = cohort_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify-cohort.xsh"
  let none = run_script(ctx, root, script, [], {})?
  assert none.code == 2
  assert none.out == ""
  assert none.err == "usage: qualify-cohort.xsh COHORT linux|asterinas|both CASE\n"
  let extra = run_script(ctx, root, script, ["clock-abi", "linux", "", "extra"], {})?
  assert extra.code == 2
  assert extra.err == "usage: qualify-cohort.xsh COHORT linux|asterinas|both CASE\n"
  let cohort = run_script(ctx, root, script, ["bogus", "linux", ""], {})?
  assert cohort.code == 2
  assert cohort.err == "qualification: unknown cohort: bogus\n"
  let case_name = run_script(ctx, root, script, ["clock-abi", "linux", "nope"], {})?
  assert case_name.code == 2
  assert case_name.err == "qualification: unknown clock-abi case: nope\n"
  let backend = run_script(ctx, root, script, ["clock-abi", "bogus", "clock_adjust"], {})?
  assert backend.code == 2
  assert backend.out == "" and backend.err == ""
  let ordering = run_script(ctx, root, script, ["clock-abi", "bogus", "nope"], {})?
  assert ordering.code == 2
  assert ordering.err == "qualification: unknown clock-abi case: nope\n"
}

test test_qualify_cohort_orders_backends_compares_transcripts_and_reports_cases [fs, process, env, error] { |ctx|
  let root = cohort_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify-cohort.xsh"
  let trace = fp"{root}/trace"
  trace.write("")
  let quick = run_script(
    ctx,
    root,
    script,
    ["clock-abi", "both", ""],
    {
      COHORT_STUB: "quick",
      COHORT_TRACE: f"{trace}",
    },
  )?
  assert quick.code == 0, quick.err
  assert quick.err == ""
  assert quick.out == "qualification: clock-abi witness clock_adjust passed for both\nqualification: clock-abi witness leap_status passed for both\nqualification: clock-abi witness settimeofday_step passed for both\nqualification: clock-abi witness realtime_step passed for both\nqualification: clock-abi passed 4 cases for both\n", quick.out
  var expected = ""
  for _ in range(4) {
    expected += "linux start\nlinux end\nasterinas start\nasterinas end\n"
  }

  assert trace.read_text()? == expected, trace.read_text()?
  assert tmp_glob(root, "clock-abi.*")?.is_empty() == true

  let selected = run_script(
    ctx,
    root,
    script,
    ["network-state", "both", "loopback"],
    {
      COHORT_STUB: "quick",
    },
  )?
  assert selected.code == 0, selected.err
  assert selected.out == "qualification: network-state case loopback passed for both\nqualification: network-state passed 1 cases for both\n", selected.out
  assert tmp_glob(root, "network-state.*")?.is_empty() == true

  let device = run_script(ctx, root, script, ["device", "both", "sysfs"], {COHORT_STUB: "quick"})?
  assert device.code == 0, device.err
  assert device.out == "qualification: device case sysfs passed for both\nqualification: device passed 1 cases for both\n", device.out

  let expected_failure = run_script(ctx, root, script, ["device", "both", "missing"], {COHORT_STUB: "quick"})?
  assert expected_failure.code == 0, expected_failure.err
  assert expected_failure.out == "qualification: device case missing failed as required for both\nqualification: device passed 1 cases for both\n", expected_failure.out

  let witness = run_script(ctx, root, script, ["network-state", "both", "route_types"], {COHORT_STUB: "quick"})?
  assert witness.code == 0, witness.err
  assert witness.out == "qualification: network-state witness route_types passed for both\nqualification: network-state passed 1 cases for both\n", witness.out

  let ssh_login = run_script(ctx, root, script, ["ssh-login", "both", ""], {COHORT_STUB: "quick"})?
  assert ssh_login.code == 0, ssh_login.err
  assert ssh_login.out == "qualification: ssh-login case login passed for both\nqualification: ssh-login case root-allowed failed as required for both\nqualification: ssh-login case groups-dropped failed as required for both\nqualification: ssh-login case window-frozen failed as required for both\nqualification: ssh-login passed 4 cases for both\n", ssh_login.out

  for mode in ["behind", "pause"] {
    let net_trace = fp"{root}/net-trace"
    net_trace.write("")
    let ran = run_script(
      ctx,
      root,
      script,
      ["clock", "both", mode],
      {
        COHORT_STUB: "quick",
        COHORT_NET_TRACE: f"{net_trace}",
      },
    )?
    assert ran.code == 0, ran.err
    let expected_network = if mode == "pause" { "tap" } else { "" }
    assert net_trace.read_text()? == f"linux {mode} net={expected_network}\nasterinas {mode} net={expected_network}\n", net_trace.read_text()?
  }
}

test test_qualify_cohort_reports_failed_children_timeouts_and_transcript_differences [fs, process, env, error] { |ctx|
  let root = cohort_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify-cohort.xsh"
  let failed = run_script(ctx, root, script, ["clock-abi", "both", "clock_adjust"], {COHORT_STUB: "fail"})?
  assert failed.code == 1
  assert failed.out == ""
  assert failed.err.starts_with("qualification: witness-clock_adjust failed on linux\nstub witness line 7\n"), failed.err
  assert ! ("stub witness line 6" in failed.err) and "stub witness failed\n" in failed.err
  assert "qualification: witness-clock_adjust failed on asterinas\n" in failed.err
  assert "qualification: clock-abi failed; results kept in " in failed.err
  let kept = tmp_glob(root, "clock-abi.*")?
  assert kept.len() == 1
  assert (kept[0] / "witness-clock_adjust-linux.log").read_lines()?[0] == "stub witness line 1"
  reset_tmp(root)

  let timed_out = run_script(ctx, root, script, ["clock-abi", "both", "clock_adjust"], {COHORT_STUB: "timeout"})?
  assert timed_out.code == 1
  assert timed_out.err.starts_with("qualification: witness-clock_adjust failed on linux\nstub witness timeout line 6\n"), timed_out.err
  assert "stub witness timeout line 25\n" in timed_out.err
  assert "qualification: clock-abi failed; results kept in " in timed_out.err
  reset_tmp(root)

  let differed = run_script(ctx, root, script, ["network-state", "both", "loopback"], {COHORT_STUB: "differ"})?
  assert differed.code == 1
  assert differed.out == ""
  assert "+NET_EXTRA asterinas\n" in differed.err, differed.err
  assert "qualification: loopback differs between Linux and Asterinas\n" in differed.err
  assert "qualification: network-state failed; results kept in " in differed.err
  reset_tmp(root)

  let empty = run_script(ctx, root, script, ["network-state", "both", "loopback"], {COHORT_STUB: "empty"})?
  assert empty.code == 1
  assert empty.out == ""
  assert empty.err.starts_with("qualification: loopback produced no transcript\n")
  reset_tmp(root)

  let witness_differed = run_script(
    ctx,
    root,
    script,
    ["network-state", "both", "route_types"],
    {COHORT_STUB: "differ"},
  )?
  assert witness_differed.code == 1
  assert witness_differed.out == ""
  assert "+NET_EXTRA asterinas\n" in witness_differed.err
  assert "qualification: route_types differs between Linux and Asterinas\n" in witness_differed.err
  reset_tmp(root)

  let guest_failed = run_script(ctx, root, script, ["network-state", "both", "loopback"], {COHORT_STUB: "fail"})?
  assert guest_failed.code == 1
  assert guest_failed.out == ""
  assert guest_failed.err.starts_with("qualification: mode-loopback failed on linux\nstub guest line 7\n"), guest_failed.err
  assert "qualification: mode-loopback failed on asterinas\n" in guest_failed.err
  reset_tmp(root)

  let no_marker = run_script(ctx, root, script, ["device", "both", "missing"], {COHORT_STUB: "no-marker"})?
  assert no_marker.code == 1
  assert no_marker.out == ""
  assert no_marker.err.starts_with(
    "qualification: mode-missing failed on linux without reporting DEV_EVENT_MISSING\nstub guest failure\n",
  ), no_marker.err
  assert "qualification: mode-missing failed on asterinas without reporting DEV_EVENT_MISSING\n" in no_marker.err
  reset_tmp(root)

  let wrong_check = run_script(ctx, root, script, ["ssh-login", "both", "window-frozen"], {COHORT_STUB: "no-marker"})?
  assert wrong_check.code == 1
  assert wrong_check.err.starts_with(
    "qualification: mode-window-frozen failed on linux without reporting SSH_CHECK_FAILED pty-window-change\nstub guest failure\n",
  ), wrong_check.err
  reset_tmp(root)

  let unexpected_pass = run_script(ctx, root, script, ["device", "both", "missing"], {COHORT_STUB: "missing-pass"})?
  assert unexpected_pass.code == 1
  assert unexpected_pass.out == ""
  assert unexpected_pass.err.starts_with("qualification: mode-missing passed on linux but must fail\n"), unexpected_pass.err
  assert "qualification: mode-missing passed on asterinas but must fail\n" in unexpected_pass.err
  reset_tmp(root)

  let source = fp"{root}/asterinas/test/initramfs/src/regression/time/clock_adjust.c"
  source.remove()
  let missing = run_script(ctx, root, script, ["clock-abi", "linux", "clock_adjust"], {COHORT_STUB: "quick"})?
  assert missing.code == 1
  assert missing.out == ""
  assert missing.err.starts_with("qualification: witness-clock_adjust failed on linux\nrun-witness: cannot resolve "), missing.err
  assert "qualification: clock-abi failed; results kept in " in missing.err
}

test test_qualify_cohort_stops_children_and_removes_results_on_term_int_and_escalation [fs, process, env, time, error] { |ctx|
  let root = cohort_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify-cohort.xsh"
  let trace = fp"{root}/trace"
  trace.write("")
  for signal in ["TERM", "INT"] {
    let expected = if signal == "TERM" { 143 } else { 130 }
    let pids = fp"{root}/pids"
    pids.write("")
    let out = fp"{root}/stdout-{signal}"
    let err = fp"{root}/stderr-{signal}"
    let command = process.command_argv(
      f"{ctx.xsh_bin}",
      [f"{ctx.xsh_bin}", f"{script}", "--", "clock-abi", "both", "clock_adjust"],
      cwd: root,
      env: overlay(root, {COHORT_STUB: "hold", COHORT_PIDS: f"{pids}", COHORT_TRACE: f"{trace}"})?,
      stdout: out,
      stderr: err,
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    let pid = wait_for_text(pids)?.split("\n")[0]
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the cohort did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(pid)?
    assert out.read_text()? == "" and err.read_text()? == ""
    assert tmp_glob(root, "clock-abi.*")?.is_empty() == true
    pids.remove()
  }

  let runner_path = fp"{root}/fixtures/cancellable-runner.xsh"
  runner_path.parent().mkdir()
  p"tests/system/fixtures/cancellable-runner.xsh".copy(to: runner_path, overwrite: true)
  let pids = fp"{root}/stubborn.pids"
  pids.write("")
  let out = fp"{root}/stubborn.out"
  let err = fp"{root}/stubborn.err"
  let command = process.command_argv(
    f"{ctx.xsh_bin}",
    [
      f"{ctx.xsh_bin}",
      f"{runner_path}",
      "--",
      "",
      f"{ctx.xsh_bin}",
      f"{script}",
      "--",
      "clock-abi",
      "both",
      "clock_adjust",
    ],
    cwd: root,
    env: overlay(
      root,
      {
        COHORT_STUB: "stubborn",
        COHORT_PIDS: f"{pids}",
        LAPUTA_CANCEL_GRACE_SECONDS: "6",
      },
    )?,
    stdout: out,
    stderr: err,
  )
  let outer = spawn command?
  defer outer.cancel(signal: "KILL", kill_after: 1s)
  let pid = wait_for_text(pids)?.split("\n")[0]
  process.kill(outer.pid, "TERM")
  let done = process.wait_timeout([outer], timeout: 30s)?
  assert done != null, "the outer runner did not stop"
  assert done.status.shell_code()? == 143
  assert wait_gone(pid)?
  assert tmp_glob(root, "clock-abi.*")?.is_empty() == true
}

const STORAGE_DOCKER = r"""#!/bin/sh
if [ -n "${FAKE_DOCKER_LOG:-}" ]; then
  printf 'CALL' >> "$FAKE_DOCKER_LOG"
  for a in "$@"; do printf ' [%s]' "$a" >> "$FAKE_DOCKER_LOG"; done
  printf '\n' >> "$FAKE_DOCKER_LOG"
fi
case "$1" in
  image) printf 'sha256:fake\n' ;;
  run)
    if [ -n "${FAKE_DOCKER_FAIL:-}" ]; then
      printf 'fake docker failure\n' >&2
      exit 1
    fi
    out=""
    for a in "$@"; do
      case "$a" in
        type=bind,src=*,dst=/out) s=${a#type=bind,src=}; out=${s%,dst=/out} ;;
      esac
    done
    [ -z "$out" ] || printf 'witness-binary\n' > "$out/witness"
    ;;
  *) exit 2 ;;
esac
exit 0"""

const STORAGE_TRUNCATE = r"""#!/bin/sh
for a in "$@"; do last="$a"; done
: > "$last"
"""

const STORAGE_MKE2FS = r"""#!/bin/sh
for a in "$@"; do last="$a"; done
{
  printf 'state=1\nmounts=0\nfault=none\ncorrupt=no\nlog=0\nfirst_data=0\ndd_seek=none\n'
} > "$last"
"""

const STORAGE_OD = r"""#!/bin/sh
offset=""
file=""
next=0
for a in "$@"; do
  if [ "$next" = 1 ]; then offset="$a"; next=0; continue; fi
  case "$a" in
    -j) next=1 ;;
    -An|-tu2|-tu4|-N2|-N4) ;;
    *) file="$a" ;;
  esac
done
get() {
  while IFS= read -r line; do
    case "$line" in "$1="*) printf '%s' "${line#"$1="}"; return ;; esac
  done < "$file"
}
case "$offset" in
  1082) value="$(get state)" ;;
  1076) value="$(get mounts)" ;;
  1048) value="$(get log)" ;;
  1044) value="$(get first_data)" ;;
  *) printf 'fake od: unknown offset %s\n' "$offset" >&2; exit 2 ;;
esac
printf '   %s\n' "${value:-0}"
"""

const STORAGE_DD = r"""#!/bin/sh
of=""
seek=""
for a in "$@"; do
  case "$a" in
    of=*) of=${a#of=} ;;
    seek=*) seek=${a#seek=} ;;
  esac
done
cat > /dev/null
set_field() {
  file="$1" key="$2" value="$3"
  tmp="$file.tmp"
  : > "$tmp"
  while IFS= read -r line; do
    case "$line" in "$key="*) printf '%s=%s\n' "$key" "$value" >> "$tmp" ;; *) printf '%s\n' "$line" >> "$tmp" ;; esac
  done < "$file"
  mv -f -- "$tmp" "$file"
}
set_field "$of" corrupt yes
set_field "$of" fault "${FAKE_DD_FAULT:-noise}"
set_field "$of" dd_seek "$seek"
exit 0
"""

const STORAGE_E2FSCK = r"""#!/bin/sh
mode=""
file=""
for a in "$@"; do
  case "$a" in
    -fn) mode=fn ;;
    -fy) mode=fy ;;
    *) file="$a" ;;
  esac
done
get() {
  while IFS= read -r line; do
    case "$line" in "$1="*) printf '%s' "${line#"$1="}"; return ;; esac
  done < "$file"
}
set_field() {
  file="$1" key="$2" value="$3"
  tmp="$file.tmp"
  : > "$tmp"
  while IFS= read -r line; do
    case "$line" in "$key="*) printf '%s=%s\n' "$key" "$value" >> "$tmp" ;; *) printf '%s\n' "$line" >> "$tmp" ;; esac
  done < "$file"
  mv -f -- "$tmp" "$file"
}
fault="$(get fault)"
case "$mode" in
  fn)
    case "$fault" in
      none) exit 0 ;;
      noise) exit 1 ;;
      unrecoverable) exit 4 ;;
      *) exit 8 ;;
    esac
    ;;
  fy)
    case "$fault" in
      noise) set_field "$file" fault none; set_field "$file" corrupt no; exit 1 ;;
      unrecoverable) exit 4 ;;
      *) exit 0 ;;
    esac
    ;;
  *) exit 2 ;;
esac
"""

const STORAGE_INJECT_STUB = r"""##! Fake inject-guest-file for storage-cohort.
proc main() [fs, io, env, error] {
  if args.len() != 4 {
    io.write_stderr("usage: inject-guest-file.xsh ROOT_IMAGE HOST_FILE GUEST_PATH TOOLS_IMAGE\n")?
    io.flush_stderr()
    exit 2
  }
  let fail = env.get_or("FAKE_INJECT_FAIL", "")?
  if fail != "" {
    io.write_stderr("inject-guest-file: fake failure\n")?
    io.flush_stderr()
    exit 1
  }
  let host = fp"{args[1]}"
  let size = match host.metadata() {
    Ok(entry) => entry.size,
    else => 0,
  }
  if size == 0 {
    io.write_stderr(f"inject-guest-file: file is empty: {host}\n")?
    io.flush_stderr()
    exit 1
  }
  let root = fp"{args[0]}"
  let before = match root.read_text() {
    Ok(text) => text,
    else => "",
  }
  root.write(f"{before}inject {args[2]} {size}\n")?
}

main()?
"""

const STORAGE_LINUX_REFERENCE = r"""##! Fake linux-reference for storage-cohort.
proc main() [fs, io, env, error] {
  if args.len() != 2 {
    io.write_stderr("usage: linux-reference.xsh LINUX_PACKAGE OUTPUT_DIR\n")?
    io.flush_stderr()
    exit 2
  }
  let fail = env.get_or("FAKE_LINUX_REFERENCE_FAIL", "")?
  if fail != "" {
    io.write_stderr("linux-reference: fake failure\n")?
    io.flush_stderr()
    exit 1
  }
  let package = fp"{args[0]}"
  if (package.kind()? ?? "") != "file" {
    io.write_stderr(f"qualification: Laputa Linux package is missing: {args[0]}\n")?
    io.flush_stderr()
    exit 1
  }
  let work = fp"{args[1]}"
  work.mkdir(parents: true)?
  fp"{work}/linux-kernel".write("linux-kernel\n")?
  fp"{work}/linux-initramfs.cpio.gz".write("linux-initramfs\n")?
}

main()?
"""

const STORAGE_VM_STUB = r"""##! Fake run-storage-vm for storage-cohort.
proc get_field(path: Path, key: Str) [fs, error] -> Result[Str, Error] {
  for line in path.read_lines()? {
    if line.starts_with(f"{key}=") {
      return line[key.byte_len() + 1..]
    }
  }
  ""
}

proc set_field(path: Path, key: Str, value: Str) [fs, error] -> Result[Unit, Error] {
  var lines: List[Str] = []
  for line in path.read_lines()? {
    if line.starts_with(f"{key}=") {
      lines += [f"{key}={value}"]
    } else {
      lines += [line]
    }
  }
  path.write_lines(lines)
}

proc main() [fs, process, env, io, time, error] {
  let kind = args[0]
  let root = fp"{args[5]}"
  let state = fp"{args[6]}"
  let console = fp"{args[7]}"
  let mode = (root.parent() / "storage.mode").read_text()?.trim()
  let side = if kind == "firecracker" { "asterinas" } else { "linux" }
  let pid_file = env.get_or("FAKE_STORAGE_PID", "")?
  if pid_file != "" {
    fp"{pid_file}".write(f"{process.current_pid()?}\n")?
  }
  let stall = env.get_or("FAKE_STORAGE_STALL", "")?
  if stall != "" {
    while true {
      time.sleep(1s)?
    }
  }
  let fail = env.get_or("FAKE_STORAGE_FAIL", "")?
  if fail == "timeout" {
    io.write_stderr("storage guest timed out\n")?
    io.flush_stderr()
    exit 1
  }
  if mode == "stage" {
    let mounts = ((get_field(state, "mounts")?).parse_int() ?? 0) + 1
    set_field(state, "state", "0")?
    set_field(state, "mounts", f"{mounts}")?
    set_field(state, "fault", if fail == "unrecoverable" { "unrecoverable" } else { "noise" })?
    var lines: List[Str] = ["STORAGE_WRITING 0", "\x1b[32mSTORAGE_SYNCED\x1b[0m\r"]
    if fail == "missing-synced" {
      lines = ["STORAGE_WRITING 0"]
    }
    if fail != "payload-missing" {
      lines += ["STORAGE_PAYLOAD sha256:payload"]
    }
    console.write(lines.join("\n") + "\n")?
    if fail != "vmm-not-killed" {
      print "STORAGE_VMM_KILLED"
    }
  } else if mode == "stage-clean" {
    let mounts = ((get_field(state, "mounts")?).parse_int() ?? 0) + 1
    set_field(state, "state", "0")?
    set_field(state, "mounts", f"{mounts}")?
    if fail == "unclean-inconsistent" {
      set_field(state, "fault", "noise")?
    }
    console.write("STORAGE_SYNCED\nSTORAGE_READY\nSTORAGE_PAYLOAD sha256:payload\n")?
    if fail != "vmm-not-killed" {
      print "STORAGE_VMM_KILLED"
    }
  } else if mode == "full" {
    let mounts = ((get_field(state, "mounts")?).parse_int() ?? 0) + 1
    set_field(state, "mounts", f"{mounts}")?
    if fail == "full-not-clean" {
      set_field(state, "fault", "noise")?
    }
    let done = if side == "linux" { "100" } else { "200" }
    var lines: List[Str] = []
    if fail != "full-enospc-missing" {
      lines += ["STORAGE_FULL_ENOSPC 28"]
    }
    lines += [f"STORAGE_FULL_DONE {done}", "STORAGE_PAYLOAD sha256:payload"]
    console.write(lines.join("\n") + "\n")?
  } else if mode == "prepare" {
    let mounts = ((get_field(state, "mounts")?).parse_int() ?? 0) + 1
    set_field(state, "mounts", f"{mounts}")?
    if fail == "prepare-not-clean" {
      set_field(state, "fault", "noise")?
    }
    console.write("STORAGE_PREPARED\nSTORAGE_PAYLOAD sha256:payload\n")?
  } else if mode == "corrupt" {
    if fail == "corrupt-mounted" {
      console.write("STORAGE_CORRUPT_MOUNTED\n")?
    } else {
      let errno = if side == "linux" { "117" } else { "5" }
      var lines: List[Str] = [f"STORAGE_CORRUPT_REFUSED errno={errno}"]
      if env.get_or("FAKE_STORAGE_DIFFER", "")? != "" {
        lines += [f"STORAGE_SIDE {side}"]
      }
      console.write(lines.join("\n") + "\n")?
    }
    if fail == "digest-change" {
      let before = state.read_text()?
      state.write(f"{before}tampered\n")?
    }
  } else if mode == "verify" {
    if fail != "mount-not-advance" {
      let mounts = ((get_field(state, "mounts")?).parse_int() ?? 0) + 1
      set_field(state, "mounts", f"{mounts}")?
    }
    if fail == "verify-flag-change" {
      let value = get_field(state, "state")?
      set_field(state, "state", if value == "1" { "0" } else { "1" })?
    }
    if fail == "verify-not-clean" {
      set_field(state, "fault", "noise")?
    }
    let payload = if fail == "verify-mismatch" { "STORAGE_VERIFY sha256:other" } else { "STORAGE_VERIFY sha256:payload" }
    console.write(f"STORAGE_VERIFY_OK\n{payload}\n")?
  } else {
    console.write("")?
    exit 2
  }
}

main()?
"""

proc storage_root(ctx: TestContext) -> Result[Path, Error] {
  let root = cohort_root(ctx)?
  copy_infra(
    root,
    [
      "storage-cohort.xsh",
      "cancellable.xsh",
      "cpu_budget.xsh",
      "inject-guest-file.xsh",
      "linux-reference.xsh",
      "run-storage-vm.xsh",
    ],
  )
  for tool in ["docker", "truncate", "mke2fs", "od", "dd", "e2fsck"] {
    let body = if tool == "docker" {
      STORAGE_DOCKER
    } else if tool == "truncate" {
      STORAGE_TRUNCATE
    } else if tool == "mke2fs" {
      STORAGE_MKE2FS
    } else if tool == "od" {
      STORAGE_OD
    } else if tool == "dd" {
      STORAGE_DD
    } else {
      STORAGE_E2FSCK
    }
    write_script(fp"{root}/bin/{tool}", body)
  }

  write_script(fp"{root}/{INFRA}/inject-guest-file.xsh", STORAGE_INJECT_STUB)
  write_script(fp"{root}/{INFRA}/linux-reference.xsh", STORAGE_LINUX_REFERENCE)
  write_script(fp"{root}/{INFRA}/run-storage-vm.xsh", STORAGE_VM_STUB)
  let bundle = fp"{root}/.out/asterinas-firecracker/builds/fake"
  fp"{bundle}/firecracker.json".write("""{
  "machine-config": {"vcpu_count": 2, "mem_size_mib": 512},
  "drives": [{"drive_id": "laputa-root", "path_on_host": "old-root", "is_root_device": true, "is_read_only": false}]
}
""")
  fp"{bundle}/laputa-root.ext2".write("root-image\n")
  fp"{root}/.out/asterinas-firecracker/linux-package.tar.gz".write("linux-package\n")
  fp"{root}/.out/asterinas-firecracker/bin".mkdir()
  write_script(fp"{root}/.out/asterinas-firecracker/bin/firecracker", "#!/bin/sh\nexit 0\n")
  fp"{root}/asterinas/test/initramfs/src/regression/storage".mkdir()
  fp"{root}/asterinas/test/initramfs/src/regression/storage/qualify.c".write("int main(void) { return 0; }\n")
  root
}

test test_storage_cohort_validates_arguments_and_cases [fs, process, env, error] { |ctx|
  let root = storage_root(ctx)?
  let script = fp"{root}/{INFRA}/storage-cohort.xsh"
  let none = run_script(ctx, root, script, [], {})?
  assert none.code == 2
  assert none.out == ""
  assert none.err == "usage: storage-cohort.xsh linux|asterinas|both CASE\n"
  let backend = run_script(ctx, root, script, ["bogus", "dirty"], {})?
  assert backend.code == 2
  assert backend.out == "" and backend.err == ""
  let case_name = run_script(ctx, root, script, ["both", "bogus"], {})?
  assert case_name.code == 2
  assert case_name.err == "qualification: unknown storage case: bogus\n"
  let ordering = run_script(ctx, root, script, ["bogus", "bogus"], {})?
  assert ordering.code == 2
  assert ordering.err == ""
  let missing = fp"{root}/missing-linux-package.tar.gz"
  let package = run_script(ctx, root, script, ["linux", "dirty"], {LAPUTA_LINUX_KERNEL_PACKAGE: f"{missing}"})?
  assert package.code == 1
  assert package.out == ""
  assert f"qualification: Laputa Linux package is missing: {missing}\nqualification: could not prepare the Linux reference for linux\n" in package.err
  assert "qualification: storage failed; results kept in " in package.err
}

test test_storage_cohort_runs_each_case_and_records_evidence [fs, process, env, error] { |ctx|
  let root = storage_root(ctx)?
  let script = fp"{root}/{INFRA}/storage-cohort.xsh"
  let all = run_script(ctx, root, script, ["both", ""], {})?
  assert all.code == 0, all.err
  assert all.err == ""
  assert all.out == "qualification: storage dirty passed for linux (repaired)\nqualification: storage full passed for linux\nqualification: storage unclean passed for linux\nqualification: storage corrupt passed for linux (repaired)\nqualification: storage dirty passed for asterinas (repaired)\nqualification: storage full passed for asterinas\nqualification: storage unclean passed for asterinas\nqualification: storage corrupt passed for asterinas (repaired)\nqualification: storage passed 8 cases for both\n", all.out
  assert tmp_glob(root, "storage.*")?.is_empty() == true

  let kept_run = run_script(
    ctx,
    root,
    script,
    ["asterinas", "corrupt"],
    {
      LAPUTA_STORAGE_KEEP: "1",
      FAKE_DD_FAULT: "unrecoverable",
    },
  )?
  assert kept_run.code == 0, kept_run.err
  assert kept_run.out.ends_with("qualification: storage passed 1 cases for asterinas\n")
  let kept = tmp_glob(root, "storage.*")?
  assert kept.len() == 1
  let work = kept[0]
  assert "qualification: storage evidence kept in " in kept_run.out
  assert (work / "asterinas/corrupt/classification").read_text()? == "unrecoverable\n"
  assert (work / "asterinas/corrupt/state.img").read_text()? == "state=1\nmounts=1\nfault=none\ncorrupt=no\nlog=0\nfirst_data=0\ndd_seek=none\n"
  assert "dd_seek=1028" in (work / "asterinas/corrupt/corrupt.img").read_text()?
  assert "STORAGE_CORRUPT_REFUSED errno=5" in (work / "asterinas/corrupt/transcript").read_text()?
  let config = json.read(fp"{work}/asterinas/corrupt/firecracker.json")?.require(Record)?
  assert json.get(config, ["drives", 1, "drive_id"], "").require(Str)? == "storage-state"
  assert "inject usr/lib/asterinas/storage.mode" in (work / "asterinas/corrupt/root/root.ext2").read_text()?
  reset_tmp(root)
}

test test_storage_cohort_reports_guest_and_classification_failures [fs, process, env, error] { |ctx|
  let root = storage_root(ctx)?
  let script = fp"{root}/{INFRA}/storage-cohort.xsh"
  let timeout = run_script(ctx, root, script, ["asterinas", "dirty"], {FAKE_STORAGE_FAIL: "timeout"})?
  assert timeout.code == 1
  assert timeout.out == ""
  assert timeout.err.starts_with("qualification: dirty guest did not reach its write marker on asterinas\n")
  assert "qualification: storage failed; results kept in " in timeout.err
  reset_tmp(root)

  let missing_synced = run_script(ctx, root, script, ["asterinas", "dirty"], {FAKE_STORAGE_FAIL: "missing-synced"})?
  assert missing_synced.code == 1
  assert "qualification: missing guest marker STORAGE_SYNCED in " in missing_synced.err
  reset_tmp(root)

  let payload = run_script(ctx, root, script, ["asterinas", "dirty"], {FAKE_STORAGE_FAIL: "payload-missing"})?
  assert payload.code == 1
  assert payload.err.starts_with("qualification: dirty guest printed no payload identity on asterinas\n"), payload.err
  reset_tmp(root)

  let killed = run_script(ctx, root, script, ["asterinas", "dirty"], {FAKE_STORAGE_FAIL: "vmm-not-killed"})?
  assert killed.code == 1
  assert killed.err.starts_with("qualification: dirty guest VMM was not killed on asterinas\n"), killed.err
  reset_tmp(root)

  let unrecoverable = run_script(ctx, root, script, ["asterinas", "dirty"], {FAKE_STORAGE_FAIL: "unrecoverable"})?
  assert unrecoverable.code == 1
  assert unrecoverable.err.starts_with("qualification: dirty shutdown was unrecoverable on asterinas; see "), unrecoverable.err
  reset_tmp(root)

  let verify_mismatch = run_script(ctx, root, script, ["asterinas", "full"], {FAKE_STORAGE_FAIL: "verify-mismatch"})?
  assert verify_mismatch.code == 1
  assert verify_mismatch.err.starts_with(
    "qualification: asterinas verify mismatch: expected 'STORAGE_VERIFY sha256:payload', got 'STORAGE_VERIFY sha256:other'\n",
  ), verify_mismatch.err
  reset_tmp(root)

  let mount = run_script(ctx, root, script, ["asterinas", "unclean"], {FAKE_STORAGE_FAIL: "mount-not-advance"})?
  assert mount.code == 1
  assert "mount count did not advance from 1 to 1" in mount.err
  reset_tmp(root)

  let flag = run_script(ctx, root, script, ["asterinas", "unclean"], {FAKE_STORAGE_FAIL: "verify-flag-change"})?
  assert flag.code == 1
  assert "verify image changed its clean-unmount flag" in flag.err
  reset_tmp(root)

  let full_clean = run_script(ctx, root, script, ["asterinas", "full"], {FAKE_STORAGE_FAIL: "full-not-clean"})?
  assert full_clean.code == 1
  assert full_clean.err.starts_with("qualification: filesystem-full volume is not clean on asterinas (e2fsck 1)\n")
  reset_tmp(root)

  let enospc = run_script(ctx, root, script, ["asterinas", "full"], {FAKE_STORAGE_FAIL: "full-enospc-missing"})?
  assert enospc.code == 1
  assert enospc.err.starts_with("qualification: missing guest marker STORAGE_FULL_ENOSPC 28 in ")
  reset_tmp(root)

  let unclean = run_script(ctx, root, script, ["asterinas", "unclean"], {FAKE_STORAGE_FAIL: "unclean-inconsistent"})?
  assert unclean.code == 1
  assert unclean.err.starts_with("qualification: synced unclean image is not consistent on asterinas (e2fsck 1)\n")
  reset_tmp(root)

  let prepare = run_script(ctx, root, script, ["asterinas", "corrupt"], {FAKE_STORAGE_FAIL: "prepare-not-clean"})?
  assert prepare.code == 1
  assert prepare.err.starts_with(
    "qualification: cleanly unmounted prepared image is not clean on asterinas (e2fsck 1)\n",
  )
  reset_tmp(root)

  let mounted = run_script(ctx, root, script, ["asterinas", "corrupt"], {FAKE_STORAGE_FAIL: "corrupt-mounted"})?
  assert mounted.code == 1
  assert "qualification: missing guest marker STORAGE_CORRUPT_REFUSED in " in mounted.err
  assert "qualification: corrupt image was silently mounted writable on asterinas\n" in mounted.err
  reset_tmp(root)

  let tampered = run_script(ctx, root, script, ["asterinas", "corrupt"], {FAKE_STORAGE_FAIL: "digest-change"})?
  assert tampered.code == 1
  assert tampered.err.starts_with("qualification: corrupt mount attempt modified the image on asterinas\n")
  reset_tmp(root)

  let compile = run_script(ctx, root, script, ["asterinas", "dirty"], {FAKE_DOCKER_FAIL: "1"})?
  assert compile.code == 1
  assert "qualification: could not compile the storage witness for asterinas\n" in compile.err
  assert "qualification: storage failed; results kept in " in compile.err
  reset_tmp(root)

  let reference = run_script(ctx, root, script, ["linux", "dirty"], {FAKE_LINUX_REFERENCE_FAIL: "1"})?
  assert reference.code == 1
  assert "qualification: could not prepare the Linux reference for linux\n" in reference.err
  reset_tmp(root)

  let inject = run_script(ctx, root, script, ["asterinas", "dirty"], {FAKE_INJECT_FAIL: "1"})?
  assert inject.code == 1
  assert "qualification: could not stage the asterinas dirty guest\n" in inject.err
}

test test_storage_cohort_compares_and_normalizes_both_backend_transcripts [fs, process, env, error] { |ctx|
  let root = storage_root(ctx)?
  let script = fp"{root}/{INFRA}/storage-cohort.xsh"
  let corrupted = run_script(ctx, root, script, ["both", "corrupt"], {})?
  assert corrupted.code == 0, corrupted.err
  assert corrupted.out == "qualification: storage corrupt passed for linux (repaired)\nqualification: storage corrupt passed for asterinas (repaired)\nqualification: storage passed 2 cases for both\n"
  assert tmp_glob(root, "storage.*")?.is_empty() == true

  let differ = run_script(ctx, root, script, ["both", "corrupt"], {FAKE_STORAGE_DIFFER: "1"})?
  assert differ.code == 1
  assert differ.out == "qualification: storage corrupt passed for linux (repaired)\nqualification: storage corrupt passed for asterinas (repaired)\n", differ.out
  assert "STORAGE_SIDE" in differ.err
  assert "qualification: corrupt guest behavior differs between Linux and Asterinas\n" in differ.err
  assert "qualification: storage failed; results kept in " in differ.err
  reset_tmp(root)

  let missing = run_script(ctx, root, script, ["both", "dirty"], {FAKE_LINUX_REFERENCE_FAIL: "1"})?
  assert missing.code == 1
  assert "qualification: could not prepare the Linux reference for linux\n" in missing.err
  assert "qualification: dirty produced no Linux transcript\n" in missing.err
  assert "qualification: storage failed; results kept in " in missing.err
  reset_tmp(root)

  let kept = run_script(ctx, root, script, ["asterinas", "full"], {LAPUTA_STORAGE_KEEP: "1"})?
  assert kept.code == 0, kept.err
  let first = tmp_glob(root, "storage.*")?
  assert first.len() == 1
  let again = run_script(ctx, root, script, ["asterinas", "full"], {})?
  assert again.code == 0, again.err
  assert first[0].exists()?
  assert tmp_glob(root, "storage.*")?.len() == 1
}

test test_storage_cohort_stops_child_and_removes_work_on_term_int [fs, process, env, time, error] { |ctx|
  let root = storage_root(ctx)?
  let script = fp"{root}/{INFRA}/storage-cohort.xsh"
  for signal in ["TERM", "INT"] {
    let expected = if signal == "TERM" { 143 } else { 130 }
    let pid_file = fp"{root}/storage.pid"
    pid_file.remove()
    let out = fp"{root}/stdout-{signal}"
    let err = fp"{root}/stderr-{signal}"
    let command = process.command_argv(
      f"{ctx.xsh_bin}",
      [f"{ctx.xsh_bin}", f"{script}", "--", "asterinas", "dirty"],
      cwd: root,
      env: overlay(root, {FAKE_STORAGE_STALL: "1", FAKE_STORAGE_PID: f"{pid_file}"})?,
      stdout: out,
      stderr: err,
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    let pid = wait_for_text(pid_file)?
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the storage cohort did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(pid)?
    assert out.read_text()? == "" and err.read_text()? == ""
    assert tmp_glob(root, "storage.*")?.is_empty() == true
  }
}
