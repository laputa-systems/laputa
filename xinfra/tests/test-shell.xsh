use infra.scripts
use infra.shell

const hostile = [
  "plain",
  "",
  "-leading-hyphen",
  "--",
  "it's",
  "'",
  "''",
  "a b",
  "tab\there",
  "line\nbreak",
  "trailing newline\n",
  "$HOME",
  "$(echo injected)",
  "`echo injected`",
  "; echo injected",
  "&& echo injected",
  "| cat",
  "\\",
  "\\'\\\\",
  "*",
  "~",
  "{a,b}",
  "#comment",
  "!history",
  "caf\u{e9}",
  "\u{1f980}",
  "\"double\"",
]

proc login_shells() [process, error] -> List[List[Str]] {
  let known = [["sh"], ["dash"], ["bash"], ["busybox", "sh"]]
  known |> where process.which(.[0]) is Ok(_) |> collect()
}

test quote_round_trips_hostile_values_through_every_login_shell {
  let stdin = b"stdin's text"
  let script = r"""printf '%s\0' "$@"; cat"""
  for login in login_shells() {
    for value in hostile {
      let command = shell.command(script, [value, "second"])?
      let out = run.capture --bytes @login -c $command < $stdin
      assert out.status.ok, f"{login.join(" ")}: exit for {value}"
      assert out.stdout as Str == value + "\0second\0stdin's text", f"{login.join(" ")}: {value}"
    }
  }
}

const alphabet = ["'", "\"", "\\", "$", "`", " ", "\n", "\t", "-", "*", "?", "[", "]", "{", "}", "(", ")", ";", "&", "|", "<", ">", "!", "~", "#", "%", "a", "Z", "0", "\u{e9}", "\u{1f980}"]

pure next_state(state: Int) -> Int {
  (state * 1103515245 + 12345) % 2147483648
}

type Made = {word: Str, state: Int}

pure random_word(seed: Int, length: Int) -> Made {
  var state = seed
  let pieces = collect {
    for _ in range(length) {
      state = next_state(state)
      yield alphabet[state / 65536 % alphabet.len()]
    }
  }

  Made(word: pieces.join(""), state:)
}

test random_hostile_words_round_trip_through_a_real_shell_as_single_arguments {
  var state = 20261103
  let words = collect {
    for index in range(150) {
      let made = random_word(state, index % 24)
      state = made.state
      yield made.word
    }
  }

  let script = r"""printf '%s\0' "$@" """
  let command = shell.command(script, words)?
  let out = run.capture --bytes sh -c $command
  assert out.status.ok
  let expected = words |> map { |word| word + "\0" } |> collect()
  assert out.stdout as Str == expected.join("")
}

test every_login_shell_passes_on_how_the_script_ended {
  for login in login_shells() {
    for code in [0, 1, 126, 127, 128, 143, 255] {
      let command = shell.command("exit \"$1\"", [f"{code}"])?
      let out = run.capture --text @login -c $command
      assert ! out.status.signaled(), f"{login.join(" ")}: exit {code} read as a signal"
      assert out.status.exit_code()? == code, f"{login.join(" ")}: exit {code}"
    }

    for signal in ["TERM", "KILL", "HUP"] {
      let command = shell.command("kill -\"$1\" $$", [signal])?
      let out = run.capture --text @login -c $command
      assert out.status.signaled(), f"{login.join(" ")}: SIG{signal} read as exit {out.status.exit_code() ?? -1}"
    }
  }
}

test an_interrupted_clear_keeps_the_other_owed_runs [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "interrupted-clear")?
  let record = fp"{root}/lock.owed"
  record.write("nginx conf\nsshd conf\n")
  let bin = fp"{root}/bin"
  bin.mkdir()
  let awk = fp"{bin}/awk"
  awk.write("""#!/bin/sh
case "$*" in
  *found*) exec /usr/bin/awk "$@" ;;
esac
kill -TERM "$PPID"
""")
  awk.chmod(0o755)

  let command = shell.command(scripts.clear_owed, [f"{record}", "sshd"])?
  let search = f"PATH={bin}:/usr/bin:/bin"
  let out = run.capture --text env $search sh -c $command
  assert ! out.status.ok
  assert record.read_text()? == "nginx conf\nsshd conf\n"
  assert (fs.children(root)? |> collect()).len() == 2
}

test recording_owed_runs_keeps_what_was_there_once [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "record-owed")?
  let record = fp"{root}/lock.owed"
  for _ in [1, 2] {
    let command = shell.command(scripts.record_owed, [f"{record}", "sshd", "conf", "nginx", "conf"])?
    let out = run.capture --text sh -c $command
    assert out.status.ok, out.stderr
  }
  assert record.read_text()? == "sshd conf\nnginx conf\n"
}
