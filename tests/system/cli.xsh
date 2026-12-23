##! Behavior coverage for the closed typed Laputa command parser.
use system.cli as laputa_cli

test test_laputa_cli_exports_the_closed_command_type [error] {
  let command: laputa_cli.LaputaCommand = laputa_cli.LaputaPlan
  assert laputa_cli.command_text(command) == "plan"
}

test test_laputa_cli_parses_only_typed_public_commands [error] {
  let planned = laputa_cli.parse(["plan", "qemu-tinyland-ghostty"])?
  assert laputa_cli.command_text(planned.command) == "plan"
  assert planned.profile_name == "qemu-tinyland-ghostty"

  let built = laputa_cli.parse(["build", "qemu-tinyland-ghostty", "--jobs", "3"])?
  assert laputa_cli.command_text(built.command) == "build"
  assert built.jobs == 3
  assert built.keep == 1

  assert ! built.native
  assert laputa_cli.parse(["plan", "qemu-developer", "--native"])?.native
  let in_place = laputa_cli.parse(["build", "qemu-developer", "--native", "--jobs", "2"])?
  assert in_place.native and in_place.jobs == 2
  for command in ["test", "boot", "clean"] {
    assert laputa_cli.parse([command, "qemu-developer", "--native"]) is Err(_)
  }

  let kept = laputa_cli.parse(["build", "qemu-tinyland-ghostty", "--keep", "3"])?
  assert kept.keep == 3

  for command in ["test", "boot"] {
    let ensured = laputa_cli.parse([command, "qemu-tinyland-ghostty", "--jobs", "2"])?
    assert ensured.jobs == 2
  }

  for command in ["test", "boot", "clean"] {
    assert laputa_cli.command_text(laputa_cli.parse([command, "qemu-tinyland-ghostty"])?.command) == command
  }
}

test test_laputa_cli_rejects_ambiguous_or_invalid_arguments [error] {
  for argv in [
    [
      "world-plan",
      "qemu-tinyland-ghostty",
    ],
    [
      "plan",
    ],
    [
      "plan",
      "qemu-tinyland-ghostty",
      "--jobs",
      "2",
    ],
    [
      "build",
      "qemu-tinyland-ghostty",
      "--jobs",
      "0",
    ],
    [
      "build",
      "qemu-tinyland-ghostty",
      "--keep",
      "0",
    ],
    [
      "plan",
      "qemu-tinyland-ghostty",
      "--keep",
      "2",
    ],
  ] {
    match laputa_cli.parse(argv) {
      Ok(_) => assert false
      Err(_) => {}
    }
  }
}

test test_laputa_test_and_boot_dispatch_through_the_current_build_path [fs, error] {
  let source = p"system/cli.xsh".read_text()?
  assert """LaputaTest => {
      let outputs = build.build_profile""" in source
  assert """LaputaBoot => {
      let outputs = build.build_profile""" in source
  assert ! ("LaputaTest => qemu.run_test" in source)
  assert ! ("LaputaBoot => qemu.boot" in source)
}
