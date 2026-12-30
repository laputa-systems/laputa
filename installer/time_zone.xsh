##! The time zone of an installed desktop, whose clock shows UTC without one.
use phase

const ZONES = "usr/share/zoneinfo"
const zone_part_re = rx"^[A-Za-z0-9_+-]+$"

pure stays_below(name: Str) -> Bool {
  [part for part in name.split("/") if ! zone_part_re.matches(part)].is_empty()
}

## Whether the system at ROOT has time zones to choose from.
export proc has_zones(root: Path) [fs, error] -> Result[Bool, Error] {
  fp"{root}/{ZONES}".is_dir() ?? false
}

## Whether NAME, such as Europe/Berlin, is a time zone of the system at ROOT.
export proc is_zone(root: Path, name: Str) [fs, error] -> Result[Bool, Error] {
  return Ok(false) unless stays_below(name)
  let zone = fp"{root}/{ZONES}/{name}"
  return Ok(false) unless zone.is_file() ?? false
  bytes.read_at(zone, 0, 4)? == b"TZif"
}

## Ask for a time zone of the system at ROOT until the answer is one or empty, which leaves the clock at UTC.
export proc ask_zone(root: Path) [fs, process, error, io] -> Result[Str?, Error] {
  while true {
    phase.phase_write_text("Time zone, such as Europe/Berlin [UTC]: ")
    let answer = io.stdin_line()?.trim()
    return Ok(null) when answer == ""
    return Ok(answer) when is_zone(root, answer)?
    if stays_below(answer) and (fp"{root}/{ZONES}/{answer}".is_dir() ?? false) {
      phase.phase_write_line(f"{answer} has: {zones_in(root, answer)?}")
    } else {
      phase.phase_write_line(f"There is no time zone {answer}. Type a region to see its places: {zones_in(root, "")?}")
    }
  }

  fail "no time zone was given"
}

# The regions, or the places of one.
proc zones_in(root: Path, region: Str) -> Result[Str, Error] {
  let names: List[Str] = collect {
    for entry in fs.children(fp"{root}/{ZONES}/{region}")? |> sort-by .name {
      yield entry.name when entry.kind == "dir" or (region != "" and is_zone(root, f"{region}/{entry.name}")?)
    }
  }
  names.join(" ")
}

## Give the system whose /etc is below ROOT the time zone NAME.
export proc set_zone(root: Path, name: Str) [fs, error] -> Result[Unit, Error] {
  fp"{root}/etc/localtime".symlink(to: fp"/{ZONES}/{name}")
}
