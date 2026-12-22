##! Account native batch console logs against the discovered test identities. Usage: xsh infra/asterinas/account-native.xsh -- DISCOVERED_IDS_JSON RESULT_DIR [--baseline ACCOUNTING_JSON]

const USAGE = "usage: account-native.sh DISCOVERED_IDS_JSON RESULT_DIR [--baseline ACCOUNTING_JSON]"
const ANSI = rx"\x1b\[[0-9;]*m"
const ID_TAIL = rx"(core/tests|dev/tests|tests/xsh|showcase/tests)/\S*\.xsh::\S+$"
const CANCELLED = rx"^---- ((core/tests|dev/tests|tests/xsh|showcase/tests)/\S*\.xsh::\S+) ----$"
const OUTCOME_FIELDS = ["discovered", "passed", "failed", "skipped", "unknown", "unexecuted", "interrupted_modules"]

proc refuse(message: Str, code: Int) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

proc outcome_of(text: Str) -> Str {
  if text.starts_with("ok ") { "passed" } else if text.starts_with("skipped") { "skipped" } else if text.starts_with("FAILED") or text.starts_with("TIMEOUT ") { "failed" } else { "" }
}

proc cleaned_log(path: Path) [fs, error] -> Result[Str, Error] {
  let data = path.read_bytes()?
  Ok(ANSI.replace(data.decode_lossy(), with: "").replace("\r", with: ""))
}

proc sorted(values: List[Str]) -> List[Str] {
  values |> sort() |> collect
}

proc require_identities(document: Any) -> Result[List[Str], Error] {
  document.require(List[Str])
}

proc main() [fs, process, env, io, error] {
  let argv = args
  let valid = argv.len() == 2 or (argv.len() == 4 and argv[2] == "--baseline")
  if !valid {
    refuse(USAGE, 2)
  }
  let discovered_path = fp"{argv[0]}"
  let result_dir = fp"{argv[1]}"
  let baseline = if argv.len() == 4 { argv[3] } else { "" }

  let discovered_ok = match fs.stat(discovered_path, follow_symlinks: true) {
    Ok(entry) => entry.size > 0 and entry.kind == "file"
    Err(_) => false
  }
  if !discovered_ok {
    refuse(f"account-native: discovered identities are missing: {argv[0]}", 1)
  }
  let interrupted_ok = match fs.stat(result_dir / "interrupted.txt", follow_symlinks: true) {
    Ok(entry) => entry.kind == "file"
    Err(_) => false
  }
  if !interrupted_ok {
    refuse(f"account-native: not a native batch result directory: {argv[1]}", 1)
  }

  var logs: List[Path] = []
  for entry in fs.children(result_dir, ordered: true)? {
    if !entry.name.starts_with(".") and entry.name.ends_with(".console.log") {
      logs += [entry.path]
    }
  }
  if logs.is_empty() {
    refuse(f"account-native: no console logs in {argv[1]}", 1)
  }
  var combined = ""
  for log in logs {
    combined += cleaned_log(log)?
  }

  (result_dir / "accounting.json").write("")
  let discovered = match json.read(discovered_path) {
    Ok(document) => require_identities(document)?
    Err(problem) => {
      io.write_stderr(f"Error: \"{argv[0]}\": {problem.message}\n")
      io.flush_stderr()
      exit 2
    }
  }
  let interrupted_text = (result_dir / "interrupted.txt").read_bytes()?.decode_lossy()
  let interrupted_modules = [part for part in interrupted_text.split("\n") if part != ""]

  var observed: Map[Str] = {}
  let lines = combined.split("\n")
  for index in range(lines.len()) {
    let line = lines[index]
    if " ... " in line {
      let pieces = line.split(" ... ")
      if pieces.len() >= 2 {
        let matches = ID_TAIL.find(pieces[0])
        if !matches.is_empty() {
          let outcome = outcome_of(pieces[1])
          if outcome != "" {
            observed[matches[0].text] = outcome
          }
        }
      }
    } else if line == "test did not produce a result during bounded cancellation" and index >= 2 {
      if lines[index - 1].starts_with("TIMEOUT after ") {
        let captures = CANCELLED.captures(lines[index - 2])
        if captures.len() >= 2 {
          observed[captures[1]] = "failed"
        }
      }
    }
  }

  var accepted: Map[Str] = {}
  for {key: id, value: outcome} in observed {
    let module = id.split("::")[0]
    if !(module in interrupted_modules) and !(id in interrupted_modules) {
      accepted[id] = outcome
    }
  }
  var passed: List[Str] = []
  var failed: List[Str] = []
  var skipped: List[Str] = []
  for {key: id, value: outcome} in accepted {
    if outcome == "passed" {
      passed += [id]
    } else if outcome == "failed" {
      failed += [id]
    } else if outcome == "skipped" {
      skipped += [id]
    }
  }
  passed = sorted(passed)
  failed = sorted(failed)
  skipped = sorted(skipped)
  let observed_ids = [key for {key, value} in observed]
  let unknown = sorted([id for id in observed_ids if !(id in discovered)])
  let accepted_ids = [key for {key, value} in accepted]
  let unexecuted = sorted([id for id in discovered if !(id in accepted_ids)])

  let accounting = {
    discovered: discovered.len(),
    passed: passed,
    failed: failed,
    skipped: skipped,
    unknown: unknown,
    unexecuted: unexecuted,
    interrupted_modules: interrupted_modules,
  }
  let encoded = json.encode(accounting, pretty: true, field_order: OUTCOME_FIELDS)?
  (result_dir / "accounting.json").write(encoded + "\n")

  print f"discovered {discovered.len()} passed {passed.len()} failed {failed.len()} skipped {skipped.len()} unexecuted {unexecuted.len()} unknown {unknown.len()}"
  var status = 0
  if !(discovered.len() > 0 and passed.len() + failed.len() + skipped.len() > 0 and unknown.is_empty()) {
    io.write_stderr("account-native: no discovered cases, no results, or results for unknown cases\n")
    io.flush_stderr()
    status = 1
  }
  if baseline != "" {
    let base_document = match json.read(fp"{baseline}") {
      Ok(document) => document
      Err(problem) => {
        io.write_stderr(f"Error: \"{baseline}\": {problem.message}\n")
        io.flush_stderr()
        exit 2
      }
    }
    let base_passed = match json.get(base_document, ["passed"]) {
      Ok(value) => value.require(List[Str])?
      Err(_) => []
    }
    let lost = [id for id in base_passed if !(id in passed)]
    if !lost.is_empty() {
      io.write_stderr("account-native: cases that passed at the baseline no longer pass:\n")
      io.write_stderr(lost.join("\n") + "\n")
      io.flush_stderr()
      status = 1
    }
  }
  exit status
}

main()
