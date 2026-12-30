##! Who may use each device node. Root owns them all; the policy names the group and the mode. The kernel makes and removes the nodes.

## The policies. On "kiosk" and "desktop", any program may render on the GPU; a render node can't change the display. On "desktop", the user's session also plays sound itself.
export enum Name: Str { Standard = "standard", Kiosk = "kiosk", Desktop = "desktop" }

## Which names below /dev a rule covers. A numbered name is one of the prefixes and at least one digit.
export enum Names { Named(List[Str]), Numbered(List[Str]), Below(Str), Every }

## What the group GROUP may do with a node.
export type Access = {group: Str, mode: Int}

## One rule. SUBSYSTEM is null when the name alone decides.
export type Rule = {subsystem: Str?, names: Names, access: Access}

## The access of a node that no rule covers: root only.
export const UNLISTED: Access = Access("root", 0o660)

type Differences = {sound: Str, render: Access}

pure rules_with(own: Differences) -> List[Rule] {
  [
    {subsystem: null, names: .Named(["null", "zero", "full", "random", "urandom"]), access: {group: "root", mode: 0o666}},
    {subsystem: null, names: .Named(["ptmx", "tty"]), access: {group: "tty", mode: 0o666}},
    {subsystem: null, names: .Named(["console"]), access: {group: "tty", mode: 0o620}},
    {subsystem: "block", names: .Every, access: {group: "disk", mode: 0o660}},
    {subsystem: "input", names: .Named(["input/mice"]), access: {group: "input", mode: 0o660}},
    {subsystem: "input", names: .Numbered(["input/event", "input/mouse"]), access: {group: "input", mode: 0o660}},
    {subsystem: "sound", names: .Every, access: {group: own.sound, mode: 0o660}},
    {subsystem: "video4linux", names: .Every, access: {group: "video", mode: 0o660}},
    {subsystem: null, names: .Numbered(["dri/renderD"]), access: own.render},
    {subsystem: null, names: .Below("dri"), access: {group: "video", mode: 0o660}},
    {subsystem: null, names: .Named(["kvm"]), access: {group: "kvm", mode: 0o660}},
    {subsystem: null, names: .Numbered(["tty"]), access: {group: "tty", mode: 0o620}},
    {subsystem: null, names: .Numbered(["ttyS", "ttyUSB", "ttyACM"]), access: {group: "dialout", mode: 0o660}},
  ]
}

const OPEN_RENDERING: Access = Access("root", 0o666)

## The rules of the policy NAME, of which the first that matches a node decides.
export pure rules(name: Name) -> List[Rule] {
  match name {
    Standard => rules_with({sound: "audio", render: {group: "video", mode: 0o660}})
    Kiosk => rules_with({sound: "audio", render: OPEN_RENDERING})
    Desktop => rules_with({sound: "laputa", render: OPEN_RENDERING})
  }
}

pure covers(names: Names, name: Str) -> Bool {
  match names {
    Named(listed) => name in listed
    Numbered(prefixes) => ! [prefix for prefix in prefixes if name.starts_with(prefix) and rx"^[0-9]+$".matches(name.byte_slice(prefix.byte_len()))].is_empty()
    Below(directory) => name.starts_with(f"{directory}/")
    Every => true
  }
}

## The access that the first matching rule gives the node NAME of SUBSYSTEM.
export pure access_of(rules: List[Rule], subsystem: Str, name: Str) -> Access {
  for rule in rules {
    return rule.access when (rule.subsystem == null or rule.subsystem == subsystem) and covers(rule.names, name)
  }
  UNLISTED
}
