##! Pure parsers for the output of the observation scripts. They turn a host's
##! report into typed facts and never guess: output they cannot read becomes an
##! unreadable fact.

use infra.fact

const hex_digits = "0123456789abcdef"

pure malformed(detail: Str) -> fact.Unreadable {
  fact.Unreadable(cause: .Malformed, detail:)
}

pure hex_value(digit: Str) -> Result[Int, Error] {
  let found = hex_digits.find(digit.lower())
  guard let value = found else {
    fail f"not a hex digit: {digit}"
  }

  Ok(value)
}

## Decode lowercase or uppercase hex into the UTF-8 text it spells. Odd
## length, non-hex digits and invalid UTF-8 are errors.
export pure decode_hex(text: Str) -> Result[Str, Error] {
  guard text.byte_len() % 2 == 0 else {
    fail "odd number of hex digits"
  }

  var offset = 0
  let values = collect {
    while offset < text.byte_len() {
      let high = hex_value(text.byte_slice(offset, 1))?
      let low = hex_value(text.byte_slice(offset + 1, 1))?
      yield high * 16 + low
      offset += 2
    }
  }

  bytes.from_ints(values)?.utf8()
}

pure fields(stdout: Str) -> Map[Str, Str] {
  var table: Map[Str, Str] = {}
  for line in stdout.lines() {
    let split = line.find(" ")
    if split == null {
      table[line] = ""
    } else {
      table[line.byte_slice(0, split)] = line.byte_slice(split + 1)
    }
  }

  table
}

pure octal(text: Str) -> Result[Int, Error] {
  f"0o{text}".parse_int()
}

pure number(table: Map[Str, Str], key: Str) -> Result[Int, Error] {
  let text = table.get(key)?
  text.parse_int()
}

pure text_field(table: Map[Str, Str], key: Str) -> Result[Str, Error] {
  decode_hex(table.get(key)?)
}

pure detail_of(table: Map[Str, Str]) -> Str {
  let raw = table.get("detail") ?? ""
  decode_hex(raw) ?? raw
}

pure path_info(table: Map[Str, Str]) -> Result[fact.PathInfo, Error] {
  let kind: fact.PathKind = match table.get("kind")? {
    "dir" => .Directory
    "file" => .Regular
    "link" => .Symlink
    "other" => .Other
    else => {
      fail "unknown path kind"
    }
  }

  let digest_text = table.get("digest") ?? ""
  let digest = if digest_text == "" or digest_text == "unreadable" { null } else { digest_text }
  let target_hex = table.get("target") ?? ""
  let link_target = if kind == .Symlink { decode_hex(target_hex)? } else { null }
  Ok(fact.PathInfo(
    kind:,
    mode: octal(table.get("mode")?)?,
    uid: number(table, "uid")?,
    gid: number(table, "gid")?,
    owner: text_field(table, "owner")?,
    group: text_field(table, "group")?,
    size: number(table, "size")?,
    digest:,
    link_target:,
  ))
}

## Parse the `path_state` script output into the state of one path.
export pure path_fact(stdout: Str) -> fact.PathState {
  let table = fields(stdout)
  match table.get("state") ?? "" {
    "missing" => fact.Missing
    "found" => {
      match path_info(table) {
        Ok(info) => .Found(info)
        Err(error) => .Unseen(malformed(f"path report: {error.message}"))
      }
    }
    "blocked" => .Blocked(fact.Unreadable(cause: .Conflict, detail: detail_of(table)))
    "denied" => .Unseen(fact.Unreadable(cause: .Denied, detail: detail_of(table)))
    "error" => .Unseen(fact.Unreadable(cause: .Unavailable, detail: detail_of(table)))
    else => .Unseen(malformed(f"path report has no state: {stdout}"))
  }
}

## Parse the `package_state` script output into the state of one package.
export pure package_fact(stdout: Str) -> fact.PackageState {
  let table = fields(stdout)
  match table.get("state") ?? "" {
    "absent" => fact.NotInstalled
    "installed" => {
      let ordering: fact.Ordering? = match table.get("ordering") ?? "" {
        "lt" => .Older
        "eq" => .Same
        "gt" => .Newer
        else => null
      }
      if let Ok(version) = table.get("version") {
        if table.get("ordering") is Ok("unknown") {
          .PackageUnseen(malformed(f"apk could not order version {version}"))
        } else {
          .Installed(fact.InstalledPackage(version:, ordering:))
        }
      } else {
        .PackageUnseen(malformed("package report has no version"))
      }
    }
    "unavailable" => .PackageUnseen(fact.Unreadable(cause: .Unavailable, detail: "apk database is not readable"))
    else => .PackageUnseen(malformed(f"package report has no state: {stdout}"))
  }
}

## The passwd and group databases of a host, parsed once.
export type Accounts = {users: List[fact.UserInfo], groups: List[fact.GroupInfo]}

pure group_line(line: Str) -> Result[fact.GroupInfo, Error] {
  let parts = line.split(":")
  guard parts.len() == 4 else {
    fail f"group line has {parts.len()} fields: {line}"
  }

  let members = if parts[3] == "" { [] } else { parts[3].split(",") }
  Ok(fact.GroupInfo(name: parts[0], gid: parts[2] as Int, members:))
}

pure passwd_line(line: Str, groups: List[fact.GroupInfo]) -> Result[fact.UserInfo, Error] {
  let parts = line.split(":")
  guard parts.len() == 7 else {
    fail f"passwd line has {parts.len()} fields: {line}"
  }

  let name = parts[0]
  let gid = parts[3] as Int
  let owners = groups |> where .gid == gid |> map .name |> collect()
  let primary: Str? = if owners.is_empty() { null } else { owners[0] }
  let memberships = groups |> where name in .members |> map .name |> collect()
  Ok(fact.UserInfo(
    name:,
    uid: parts[2] as Int,
    gid:,
    group: primary,
    home: parts[5],
    shell: parts[6],
    memberships:,
  ))
}

pure section_lines(stdout: Str, marker: Str, next: Str?) -> List[Str] {
  var inside = false
  var lines = []
  for line in stdout.lines() {
    if line == marker {
      inside = true
    } else if next != null and line == next {
      inside = false
    } else if inside and line != "" {
      lines += [line]
    }
  }

  lines
}

## The account databases, or why they could not be read.
export enum AccountsState { AccountsFound(Accounts), AccountsUnseen(fact.Unreadable) }

## Parse the `accounts_state` script output. A report that is not readable or
## has a malformed line is unseen, never an empty database.
export pure accounts(stdout: Str) -> AccountsState {
  let table = fields((stdout.lines() |> first()) ?? "")
  if table.get("state") is Ok("denied") {
    return AccountsUnseen(fact.Unreadable(cause: .Denied, detail: "the account databases are not readable"))
  }

  guard stdout.starts_with("state ok\n") else {
    return AccountsUnseen(malformed(f"account report has no state: {stdout}"))
  }

  let groups: List[fact.GroupInfo] = collect {
    for line in section_lines(stdout, "@@group@@", null) {
      match group_line(line) {
        Ok(entry) => yield entry
        Err(error) => return AccountsUnseen(malformed(error.message))
      }
    }
  }

  let users: List[fact.UserInfo] = collect {
    for line in section_lines(stdout, "@@passwd@@", "@@group@@") {
      match passwd_line(line, groups) {
        Ok(entry) => yield entry
        Err(error) => return AccountsUnseen(malformed(error.message))
      }
    }
  }

  AccountsFound(Accounts(users:, groups:))
}

## The state of the named group in a parsed account database.
export pure group_fact(accounts: Accounts, name: Str) -> fact.GroupState {
  let found = accounts.groups |> where .name == name |> collect()
  if found.is_empty() { fact.NoGroup } else { .GroupFound(found[0]) }
}

## The state of the named user in a parsed account database.
export pure user_fact(accounts: Accounts, name: Str) -> fact.UserState {
  let found = accounts.users |> where .name == name |> collect()
  if found.is_empty() { fact.NoUser } else { .UserFound(found[0]) }
}

## Parse the `service_state` script output into the state of one service.
export pure service_fact(stdout: Str) -> fact.ServiceState {
  let table = fields(stdout)
  match table.get("state") ?? "" {
    "missing" => fact.NoService
    "unavailable" => .ServiceUnseen(fact.Unreadable(cause: .Unavailable, detail: "rc-service is not installed"))
    "found" => {
      let running: fact.Running = match table.get("status") ?? "" {
        "0" => .Started
        "3" => .Stopped
        "1" => .Crashed
        else => .Indeterminate
      }
      let enabled = table.get("enabled") ?? ""
      if enabled == "yes" or enabled == "no" {
        .ServiceFound(fact.ServiceInfo(enabled: enabled == "yes", running:, ready: null))
      } else {
        .ServiceUnseen(malformed("service report has no enablement"))
      }
    }
    else => .ServiceUnseen(malformed(f"service report has no state: {stdout}"))
  }
}

## Parse the `xinit_service_state` script output into the state of one xinit
## service. Existence comes from the scanned service directory; running and
## ready come from the `xinit status` line.
export pure xinit_service_fact(stdout: Str) -> fact.ServiceState {
  let table = fields(stdout)
  match table.get("state") ?? "" {
    "missing" => fact.NoService
    "unavailable" => .ServiceUnseen(fact.Unreadable(cause: .Unavailable, detail: "xinit is not installed"))
    "denied" => .ServiceUnseen(fact.Unreadable(cause: .Denied, detail: detail_of(table)))
    "error" => .ServiceUnseen(fact.Unreadable(cause: .Unavailable, detail: detail_of(table)))
    "found" => {
      let running: fact.Running = match table.get("running") ?? "" {
        "running" => .Started
        "starting" => .Started
        "dead" => .Crashed
        "down" => .Stopped
        "stopped" => .Stopped
        "pending" => .Stopped
        "finishing" => .Stopped
        else => .Indeterminate
      }
      let readiness = table.get("ready") ?? ""
      guard readiness == "true" or readiness == "false" else {
        return .ServiceUnseen(malformed("xinit status report has no readiness"))
      }

      .ServiceFound(fact.ServiceInfo(enabled: null, running:, ready: readiness == "true"))
    }
    else => .ServiceUnseen(malformed(f"xinit service report has no state: {stdout}"))
  }
}

## The utilities a host reported present and absent, and the uid it runs as.
export type Capabilities = {present: List[Str], absent: List[Str], uid: Int}

## Parse the `capabilities` script output.
export pure capabilities(stdout: Str) -> Result[Capabilities, Error] {
  var present = []
  var absent = []
  var uid = null
  var shell_ok = false
  for line in stdout.lines() {
    if line == "shell ok" {
      shell_ok = true
    } else if line.starts_with("have ") {
      present += [line.byte_slice(5)]
    } else if line.starts_with("lack ") {
      absent += [line.byte_slice(5)]
    } else if line.starts_with("uid ") {
      uid = line.byte_slice(4) as Int
    }
  }

  guard shell_ok else {
    fail "the remote shell did not run the probe"
  }

  guard let found_uid = uid else {
    fail "the remote shell did not report its uid"
  }

  Ok(Capabilities(present:, absent:, uid: found_uid))
}

pure owed_record(line: Str) -> Result[fact.OwedRecord, Error] {
  let parts = line.split(" ")
  guard parts.len() == 3 and parts[0] == "owed" and parts[1] != "" and parts[2] != "" else {
    fail f"malformed owed record line: {line}"
  }
  Ok(fact.OwedRecord(triggered: decode_hex(parts[1])?, trigger: decode_hex(parts[2])?))
}

## Parse the `read_owed` script output into the owed runs recorded on a host.
export pure owed_fact(stdout: Str) -> fact.OwedState {
  let lines = stdout.lines()
  let table = fields(stdout)
  match table.get("state") ?? "" {
    "empty" => fact.OwedFound([])
    "denied" => .OwedUnseen(fact.Unreadable(cause: .Denied, detail: detail_of(table)))
    "error" => .OwedUnseen(fact.Unreadable(cause: .Unavailable, detail: detail_of(table)))
    "malformed" => .OwedUnseen(malformed("the owed record is malformed"))
    "found" => {
      var records: List[fact.OwedRecord] = []
      for index in range(lines.len()) {
        continue when index == 0
        let line = lines[index]
        continue when line.trim() == ""
        if line.trim() == "state malformed" {
          return .OwedUnseen(malformed("the owed record is malformed"))
        }
        match owed_record(line) {
          Ok(record) => records += [record]
          Err(error) => return .OwedUnseen(malformed(error.message))
        }
      }
      .OwedFound(records)
    }
    else => .OwedUnseen(malformed(f"owed record report has no state: {stdout}"))
  }
}
