##! Applies a device policy to the nodes in /dev, from what sysfs says about each device.
use device_policy

## The two kinds of device node, each with its own device numbers.
export enum Kind: Str { Block = "block", Char = "char" }

## The device number NUMBER, "major:minor", of KIND.
export type Number = {kind: Kind, number: Str}

## A device as sysfs describes it. NAME is its path below /dev.
export type Device = {kind: Kind, rdev: Int, subsystem: Str, name: Str}

## Where the kernel's device tree and nodes are.
export type Roots = {sys: Path, dev: Path}

## A rule set with the ids that this system gives its groups. OWNER is the uid that owns every node.
export type Policy = {rules: List[device_policy.Rule], groups: Map[Int], owner: Int}

## What one message from the kernel says. LOST means that at least one message is missing.
export enum Heard { Added(Number), Unrelated, Lost, Quiet }

# ENOENT, ENXIO and ENODEV: the device went away.
const GONE = [2, 6, 19]
const MESSAGE_BYTES = 8KiB
const QUEUE_BYTES = 2MiB
const KERNEL_EVENTS = 1
const QUEUE_OVERRUN = 105
const QUEUE_EMPTY = 11

## The rules of the policy NAME, with their groups looked up.
export proc load_policy(name: device_policy.Name) [fs, error] -> Result[Policy, Error] {
  let rules = device_policy.rules(name)
  let groups = {[access.group]: group.lookup(access.group)?.gid for access in [device_policy.UNLISTED, @[rule.access for rule in rules]]}
  Policy(rules:, groups:, owner: 0)
}

pure is_gone(problem: Error) -> Bool {
  (problem.errno ?? 0) in GONE
}

## The names on the way to the node NAME, refused unless the kernel could have made each of them below /dev.
export pure node_parts(name: Str) -> Result[List[Str], Error] {
  let parts = name.split("/")
  for part in parts {
    guard part not in ["", ".", ".."] and part.byte_len() <= 255 and ! rx"[\x00-\x1f\x7f]".matches(part) else {
      fail f"the name {json.encode(name)?} is no path below /dev"
    }
  }
  parts
}

## The device in the uevent file TEXT, or null when it has no node.
export pure described(at: Number, subsystem: Str, text: Str) -> Result[Device?, Error] {
  var facts: Map[Str] = {}
  for line in text.lines() {
    let pair = line.split("=", maxsplit: 1)
    facts[pair[0]] = pair[1] when pair.len() == 2 and pair[0] not in facts
  }
  return null when "DEVNAME" not in facts
  let name = facts["DEVNAME"]
  let major = facts.get("MAJOR") ?? ""
  let minor = facts.get("MINOR") ?? ""
  guard f"{major}:{minor}" == at.number else { fail f"sysfs describes {major}:{minor} as {at.number}" }
  Device(kind: at.kind, rdev: fs.makedev(major as Int, minor as Int), subsystem:, name:)
}

proc read_device(sys: Path, at: Number) -> Result[Device?, Error] {
  let directory = fp"{sys}/dev/{at.kind}/{at.number}"
  let subsystem = fp"{directory}/subsystem".readlink()?.name()
  described(at, subsystem, fp"{directory}/uevent".read_text()?)?
}

# The directory of the node, reached without following a link. The caller closes it.
proc open_directory(dev: Path, parts: List[Str]) -> Result[Int, Error] {
  var held = unix.open_fd(dev, flags: ["directory", "nofollow"])?
  for part in parts[0..parts.len() - 1] {
    let next = unix.open_fd(fp"/proc/self/fd/{held}/{part}", flags: ["directory", "nofollow"])
    unix.close_fd(held)
    held = next?
  }
  held
}

# XSH can't hold a device node without opening the device, so the node is checked again after the change. Neither change follows a link.
proc set_access(node: Path, device: Device, uid: Int, gid: Int, mode: Int) {
  for _ in range(3) {
    let before = fs.stat(node)?
    guard before.kind == f"{device.kind}" and before.rdev == device.rdev else { fail "something else is in its place" }
    return when before.uid == uid and before.gid == gid and before.mode.bit_and(0o7777) == mode
    fs.set_owner(node, uid:, gid:)
    node.chmod(mode, follow_symlinks: false)
    return when fs.stat(node)?.ino == before.ino
  }
  fail "it is replaced again and again"
}

## Give the node of DEVICE its owner, group and mode.
export proc settle(dev: Path, policy: Policy, device: Device) [fs, process, error] {
  let access = device_policy.access_of(policy.rules, device.subsystem, device.name)
  let parts = node_parts(device.name)?
  let directory = open_directory(dev, parts)?
  defer unix.close_fd(directory)
  set_access(fp"/proc/self/fd/{directory}/{parts[-1]}", device, policy.owner, policy.groups[access.group], access.mode)
}

proc settle_listed(roots: Roots, policy: Policy, at: Number) {
  if let device = read_device(roots.sys, at)? { settle(roots.dev, policy, device) }
}

## Settle the node of the device AT, if it has one, and return whether that worked. A device that is gone needs nothing.
export proc settle_number(roots: Roots, policy: Policy, at: Number) [fs, process, error] -> Bool {
  match settle_listed(roots, policy, at) {
    Ok(_) => true
    Err(problem) => {
      eprint --flush f"devices: {at.kind} device {at.number}: {problem.message}" unless is_gone(problem)
      is_gone(problem)
    }
  }
}

## Settle every device that the kernel lists now, and return how many failed.
export proc settle_all(roots: Roots, policy: Policy) [fs, process, error] -> Result[Int, Error] {
  var failed = 0
  for kind in [Block, Char] {
    for entry in fs.children(fp"{roots.sys}/dev/{kind}", stat: false, ordered: false)? {
      failed += 1 unless settle_number(roots, policy, Number(kind:, number: entry.name))
    }
  }
  failed
}

## What MESSAGE from the netlink port SENDER announces. Only the kernel's own port, 0, is believed, and only for the device number; sysfs has the rest.
export pure heard_in(sender: Int, message: Bytes) -> Heard {
  return .Unrelated when sender != 0
  var facts: Map[Str] = {}
  for field in message.split(b"\0") {
    let pair = (field.utf8() ?? "").split("=", maxsplit: 1)
    facts[pair[0]] = pair[1] when pair.len() == 2 and pair[0] not in facts
  }
  let number = f"{facts.get("MAJOR") ?? ""}:{facts.get("MINOR") ?? ""}"
  let kind = if (facts.get("SUBSYSTEM") ?? "") == "block" { Block } else { Char }
  if (facts.get("ACTION") ?? "") == "add" and rx"^[0-9]{1,10}:[0-9]{1,10}$".matches(number) { .Added(Number(kind:, number:)) } else { .Unrelated }
}

## Start to queue the kernel's device messages.
export proc open_events() [process, error] -> Result[Int, Error] {
  let numbers = linux.net_constants()
  let events = linux.netlink_open(numbers.NETLINK_KOBJECT_UEVENT, groups: KERNEL_EVENTS)?
  linux.setsockopt_int(events, numbers.SOL_SOCKET, numbers.SO_RCVBUFFORCE, QUEUE_BYTES)
  events
}

## Queue messages first, then settle every device there is, and only then report that on the descriptor READY. Return the queue.
export proc start(roots: Roots, policy: Policy, ready: Int) [fs, net, process, error] -> Result[Int, Error] {
  let events = open_events()?
  let _ = settle_all(roots, policy)?
  unix.write_all_fd(ready, b"\n")
  unix.close_fd(ready)
  events
}

## Take the next queued message without waiting.
export proc hear(events: Int) [net, process, error] -> Result[Heard, Error] {
  let numbers = linux.net_constants()
  match linux.recvfrom(events, MESSAGE_BYTES, numbers.MSG_DONTWAIT) {
    Ok(message) => {
      return .Lost when message.flags.bit_and(numbers.MSG_TRUNC) != 0
      heard_in(bytes.unpack_le(message.address.raw, 4, offset: 4)?, message.data)
    }
    Err(problem) => {
      return .Quiet when problem.errno == QUEUE_EMPTY
      return .Lost when problem.errno == QUEUE_OVERRUN
      Err(problem)
    }
  }
}

## Handle every queued message, and scan again if one was lost. The kernel reports a full queue once and drops more messages in silence until the queue is empty, so the scan waits for that. Return whether a block device may have come.
export proc catch_up(roots: Roots, policy: Policy, events: Int) [fs, net, process, error] -> Result[Bool, Error] {
  var lost = false
  var blocks = false
  loop {
    match hear(events)? {
      Added(at) => {
        let _ = lost or settle_number(roots, policy, at)
        blocks = blocks or at.kind == .Block
      }
      Lost => lost = true
      Unrelated => ()
      Quiet => {
        return blocks unless lost
        eprint --flush "devices: the kernel dropped device messages; looking at every device again"
        let _ = settle_all(roots, policy)?
        lost = false
        blocks = true
      }
    }
  }
}
