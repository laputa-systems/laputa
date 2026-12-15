##! Exercise installed-style help without a build tree or external programs.

const FOOTER = """Maintained by Joshua Li: https://github.com/laputa-systems/gluon
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""

const MESON_COMMANDS = [
  "setup",
  "configure",
  "compile",
  "test",
  "install",
  "introspect",
  "init",
  "dist",
  "wrap",
  "subprojects",
  "rewrite",
  "devenv",
  "env2mfile",
  "format",
  "wrap list",
  "wrap install",
  "wrap update",
  "wrap info",
  "wrap search",
  "wrap status",
  "subprojects list",
  "subprojects download",
  "subprojects update",
  "subprojects purge",
  "subprojects checkout",
  "subprojects foreach",
  "subprojects packagefiles",
  "--internal exe",
  "--internal copy",
  "--internal static-link",
]

const NINJA_TOOLS = ["clean", "inputs", "multi-inputs", "compdb-targets", "graph-json", "recompact", "restat"]

type Outcome = {ok: Bool, stdout: Str, stderr: Str}

proc invoke(bindir: Path, directory: Path, exe: Str, args: List[Str]) -> Result[Outcome] {
  let program = fp"{bindir}/{exe}"
  cd (directory) {
    let result = run.capture --text env -i "PATH=" f"HOME={directory}" $program @args
    {ok: result.status.ok, stdout: result.stdout, stderr: result.stderr}
  }
}

proc help_text(bindir: Path, directory: Path, exe: Str, args: List[Str]) -> Result[Str] {
  let result = invoke(bindir, directory, exe, args)?
  assert result.ok, f"{exe} {args.join(" ")} failed: {result.stderr}"
  assert result.stderr == "", f"{exe} {args.join(" ")} wrote to stderr: {result.stderr}"
  result.stdout
}

proc check_help(bindir: Path, directory: Path) {
  for exe in ["meson", "ninja", "gluon-build"] {
    let top = help_text(bindir, directory, exe, ["--help"])?
    assert top == help_text(bindir, directory, exe, ["-h"])?, f"{exe}: -h and --help differ"
    assert top.ends_with(FOOTER) and top.split(FOOTER).len() == 2, f"{exe}: footer"
    assert top.split("\n  -h, --help ").len() == 2, f"{exe}: {top}"
    assert "Examples:\n" in top, f"{exe}: no examples"
    if exe == "meson" or exe == "gluon-build" {
      let prefix = if exe == "gluon-build" { "gluon-build meson" } else { "meson" }
      for command in MESON_COMMANDS {
        assert f"{prefix} {command}" in top, f"{exe}: {command} missing"
      }
    }

    if exe == "ninja" or exe == "gluon-build" {
      let prefix = if exe == "gluon-build" { "gluon-build ninja" } else { "ninja" }
      for tool in NINJA_TOOLS {
        assert f"{prefix} -t {tool}" in top, f"{exe}: {tool} missing"
      }
    }
  }

  assert help_text(bindir, directory, "meson", [])? == help_text(bindir, directory, "meson", ["--help"])?
  for command in MESON_COMMANDS {
    for flag in ["-h", "--help"] {
      let args = [@command.split(" "), flag]
      assert "Examples:\n" in help_text(bindir, directory, "meson", args)?, f"meson {command} {flag}"
    }
  }

  for tool in NINJA_TOOLS {
    for flag in ["-h", "--help"] {
      assert "Examples:\n" in help_text(bindir, directory, "ninja", ["-t", tool, flag])?, f"ninja -t {tool} {flag}"
      assert "Examples:\n" in help_text(bindir, directory, "gluon-build", ["ninja", "-t", tool, flag])?, f"gluon-build ninja -t {tool} {flag}"
    }
  }

  for command in MESON_COMMANDS {
    let args = ["meson", @command.split(" "), "--help"]
    assert "Examples:\n" in help_text(bindir, directory, "gluon-build", args)?, f"gluon-build meson {command}"
  }

  for flag in ["-C", "-f"] {
    let result = invoke(bindir, directory, "ninja", [flag, "--help"])?
    assert ! result.ok and ! ("Examples:\n" in result.stdout), f"ninja {flag} --help: {result.stdout}{result.stderr}"
  }

  let left = fs.children(directory)?.collect()
  assert left.is_empty(), f"help created files under {directory}"
}

proc check_in_scratch(argv: List[Str]) {
  let root = process.script_path()?.resolve()?.parent().parent()
  let bindir = if argv.is_empty() { fp"{root}/target/dist" } else { fp"{argv[0]}".resolve()? }
  with scratch = fs.tempdir_in(fp"{e"TMPDIR"?}")? {
    check_help(bindir, scratch.host_path()?)
  }
}

proc main(...argv: List[Str]) {
  if let Err(problem) = try { check_in_scratch(argv)? } {
    eprint f"help: {problem.message}"
    exit 1
  }

  print "offline help checks passed"
}
