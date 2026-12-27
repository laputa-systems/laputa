##! What the device service does to nodes, with a made-up sysfs, a made-up /dev and recorded kernel messages. The one real device is a terminal of the test's own.
use packages.baselayout.files.rootfs.usr.lib.laputa-devices.device_nodes
use packages.baselayout.files.rootfs.usr.lib.laputa-devices.device_policy

const KERNEL = 0

proc a_policy(mode: Int) -> Result[device_nodes.Policy, Error] {
  let own = unix.id()?
  device_nodes.Policy([device_policy.Rule("tty", .Every, device_policy.Access("own", mode))], {own: own.gid, root: own.gid}, own.uid)
}

proc add_device(sys: Path, kind: Str, number: Str, subsystem: Str, facts: Str) {
  let directory = fp"{sys}/dev/{kind}/{number}"
  directory.mkdir()
  fp"{directory}/subsystem".symlink(to: fp"../../../class/{subsystem}")
  fp"{directory}/uevent".write(facts)
}

pure uevent(number: Str, name: Str) -> Str {
  let parts = number.split(":")
  f"MAJOR={parts[0]}\nMINOR={parts[1]}\nDEVNAME={name}\n"
}

proc some_roots(ctx: TestContext) -> Result[device_nodes.Roots, Error] {
  let root = test.temp_dir(ctx, name: "devices")?
  for kind in ["block", "char"] { fp"{root}/sys/dev/{kind}".mkdir() }
  fp"{root}/dev".mkdir()
  device_nodes.Roots(sys: fp"{root}/sys", dev: fp"{root}/dev")
}

type Terminal = {pty: UnixPty, name: Str, number: Str}

proc a_terminal(sys: Path) -> Result[Terminal, Error] {
  let pty = unix.open_pty()?
  let name = fp"{pty.name}".name()
  let number = f"136:{name}"
  add_device(sys, "char", number, "tty", uevent(number, f"pts/{name}"))
  Terminal(pty:, name:, number:)
}

proc close(terminal: Terminal) {
  unix.close_fd(terminal.pty.master)
  unix.close_fd(terminal.pty.replica)
}

proc permissions(terminal: Terminal) -> Result[Int, Error] {
  fs.stat(fp"{terminal.pty.name}")?.mode.bit_and(0o7777)
}

pure message(fields: List[Str]) -> Bytes {
  bytes.concat([@[bytes.concat([bytes.from_text(field), b"\0"]) for field in ["add@/devices/x", @fields]]])
}

proc record(ctx: TestContext, events: List[Any]) {
  let fixture = test.temp_file(ctx, name: "messages.jsonl", contents: b"")?
  fixture.write(json.encode_lines(events)?)
  test.linux_fake(ctx, {netlink_fixture: fixture})
}

pure sent(fields: List[Str]) -> Any {
  {op: "netlink_event", type: 0, payload: message(fields).base64(), group: 1}
}

test test_a_node_gets_its_group_and_mode_and_keeps_them [fs, process, error] { |ctx|
  let roots = some_roots(ctx)?
  let terminal = a_terminal(roots.sys)?
  defer close(terminal)
  let real = {...roots, dev: p"/dev"}
  assert device_nodes.settle_all(real, a_policy(0o640)?)? == 0
  assert permissions(terminal)? == 0o640
  assert device_nodes.settle_all(real, a_policy(0o640)?)? == 0
  assert permissions(terminal)? == 0o640
  assert device_nodes.settle_all(real, a_policy(0o600)?)? == 0
  assert permissions(terminal)? == 0o600
}

test test_one_bad_device_does_not_keep_the_others_from_their_modes [fs, process, error] { |ctx|
  let roots = some_roots(ctx)?
  let terminal = a_terminal(roots.sys)?
  defer close(terminal)
  add_device(roots.sys, "char", "1:3", "mem", uevent("1:9", "null"))
  add_device(roots.sys, "char", "1:5", "mem", uevent("1:5", "../dev/zero"))
  add_device(roots.sys, "block", "1:4", "block", uevent("1:4", "no-such-node"))
  add_device(roots.sys, "char", "1:6", "mem", "MAJOR=1\nMINOR=6\n")
  assert device_nodes.settle_all({...roots, dev: p"/dev"}, a_policy(0o640)?)? == 2
  assert permissions(terminal)? == 0o640
}

test test_a_node_of_another_device_is_left_alone [fs, process, error] { |ctx|
  let roots = some_roots(ctx)?
  let terminal = a_terminal(roots.sys)?
  defer close(terminal)
  let before = permissions(terminal)?
  let name = f"pts/{terminal.name}"
  for device in [
    device_nodes.Device(.Char, fs.makedev(1, 3), subsystem: "tty", name:),
    device_nodes.Device(.Block, fs.makedev(136, terminal.name as Int), subsystem: "tty", name:),
  ] {
    assert device_nodes.settle(p"/dev", a_policy(0o640)?, device) is Err(_)
  }
  assert permissions(terminal)? == before
}

test test_no_link_below_dev_is_followed [fs, process, error] { |ctx|
  let roots = some_roots(ctx)?
  let terminal = a_terminal(roots.sys)?
  defer close(terminal)
  let before = permissions(terminal)?
  fp"{roots.dev}/leaf".symlink(to: fp"{terminal.pty.name}")
  fp"{roots.dev}/pts".symlink(to: p"/dev/pts")
  let number = fs.makedev(136, terminal.name as Int)
  for name in ["leaf", f"pts/{terminal.name}"] {
    let device = device_nodes.Device(.Char, number, subsystem: "tty", name:)
    assert device_nodes.settle(roots.dev, a_policy(0o640)?, device) is Err(_), name
  }
  assert permissions(terminal)? == before
}

test test_a_name_that_leaves_dev_or_hides_itself_is_refused {
  for name in ["", "/etc/shadow", "../etc/shadow", "a/../b", "a//b", "a/", ".", "a\nb", "a\u{1b}[2J", "a".repeat(256)?] {
    assert device_nodes.node_parts(name) is Err(_), name
  }
  assert device_nodes.node_parts("bus/usb/001/002")? == ["bus", "usb", "001", "002"]
  assert device_nodes.node_parts("a".repeat(255)?)?.len() == 1
}

test test_only_the_kernel_announces_a_device {
  let added = message(["ACTION=add", "SUBSYSTEM=block", "MAJOR=8", "MINOR=16", "DEVNAME=sdb"])
  assert device_nodes.heard_in(KERNEL, added) == .Added(device_nodes.Number(.Block, "8:16"))
  assert device_nodes.heard_in(4242, added) == .Unrelated
  let character = message(["ACTION=add", "SUBSYSTEM=input", "MAJOR=13", "MINOR=64", "MAJOR=1"])
  assert device_nodes.heard_in(KERNEL, character) == .Added(device_nodes.Number(.Char, "13:64"))
  for fields in [
    ["ACTION=remove", "SUBSYSTEM=block", "MAJOR=8", "MINOR=16"],
    ["ACTION=change", "SUBSYSTEM=block", "MAJOR=8", "MINOR=16"],
    ["ACTION=add", "SUBSYSTEM=net"],
    ["ACTION=add", "MAJOR=../..", "MINOR=16"],
    ["ACTION=add", "MAJOR=8", "MINOR=16\n"],
    ["ACTION=add", "MAJOR=", "MINOR=16"],
    [],
  ] {
    assert device_nodes.heard_in(KERNEL, message(fields)) == .Unrelated, fields.join(" ")
  }
  assert device_nodes.heard_in(KERNEL, b"") == .Unrelated
  assert device_nodes.heard_in(KERNEL, b"\xff\xfe=\0=\0\0ACTION") == .Unrelated
}

test test_an_announced_device_is_settled_and_a_gone_one_is_no_failure [fs, net, process, error] { |ctx|
  let roots = some_roots(ctx)?
  let terminal = a_terminal(roots.sys)?
  defer close(terminal)
  record(ctx, [
    sent(["ACTION=add", "SUBSYSTEM=block", "MAJOR=8", "MINOR=16", "DEVNAME=sdb"]),
    sent(["ACTION=remove", "SUBSYSTEM=tty", "MAJOR=136", f"MINOR={terminal.name}"]),
    sent(["ACTION=add", "SUBSYSTEM=tty", "MAJOR=136", f"MINOR={terminal.name}"]),
  ])
  let events = device_nodes.open_events()?
  defer unix.close_fd(events)
  assert device_nodes.catch_up({...roots, dev: p"/dev"}, a_policy(0o640)?, events)?, "a block device has come"
  assert permissions(terminal)? == 0o640
}

test test_a_new_terminal_is_no_block_device [fs, net, process, error] { |ctx|
  let roots = some_roots(ctx)?
  record(ctx, [sent(["ACTION=add", "SUBSYSTEM=tty", "MAJOR=4", "MINOR=1"]), sent(["ACTION=remove", "SUBSYSTEM=block", "MAJOR=8", "MINOR=16"])])
  let events = device_nodes.open_events()?
  defer unix.close_fd(events)
  assert ! device_nodes.catch_up({...roots, dev: p"/dev"}, a_policy(0o640)?, events)?
}

test test_the_service_is_ready_once_the_devices_are_settled [fs, net, process, error] { |ctx|
  let roots = some_roots(ctx)?
  let terminal = a_terminal(roots.sys)?
  defer close(terminal)
  record(ctx, [])
  let report = test.temp_file(ctx, name: "ready", contents: b"")?
  let events = device_nodes.start({...roots, dev: p"/dev"}, a_policy(0o640)?, unix.open_fd(report, write: true)?)?
  defer unix.close_fd(events)
  assert report.read_text()? == "\n"
  assert permissions(terminal)? == 0o640
}

test test_a_lost_message_makes_the_service_look_at_every_device [fs, net, process, error] { |ctx|
  let roots = some_roots(ctx)?
  let terminal = a_terminal(roots.sys)?
  defer close(terminal)
  record(ctx, [{op: "netlink_event", errno: 105}])
  let events = device_nodes.open_events()?
  defer unix.close_fd(events)
  assert device_nodes.catch_up({...roots, dev: p"/dev"}, a_policy(0o640)?, events)?, "a block device may have come"
  assert permissions(terminal)? == 0o640
}

test test_a_cut_message_makes_the_service_look_at_every_device [fs, net, process, error] { |ctx|
  let roots = some_roots(ctx)?
  let terminal = a_terminal(roots.sys)?
  defer close(terminal)
  record(ctx, [sent(["ACTION=add", f"PADDING={"x".repeat(9000)?}"])])
  let events = device_nodes.open_events()?
  defer unix.close_fd(events)
  assert device_nodes.catch_up({...roots, dev: p"/dev"}, a_policy(0o640)?, events)?, "a block device may have come"
  assert permissions(terminal)? == 0o640
}

test test_a_broken_socket_ends_the_service [fs, net, process, error] { |ctx|
  let roots = some_roots(ctx)?
  record(ctx, [{op: "netlink_event", errno: 9}])
  let events = device_nodes.open_events()?
  defer unix.close_fd(events)
  assert device_nodes.catch_up(roots, a_policy(0o640)?, events) is Err(_)
}
