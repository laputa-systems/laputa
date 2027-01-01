##! Tinyland's default zero-gap layout and full-width monocle on the Workstation.
use guest.qemu-workstation-proof as desk
use system.upgrade_drill as upgrade

test workstation_two_cycles_preserve_each_boundary [error] {
  let single = upgrade.upgrade_stages(false)
  let twice = upgrade.upgrade_stages(true)
  assert single.len() == 7
  assert twice.len() == 12
  assert twice[..7] == single
  let actions: List[upgrade.UpgradeAction] = [.Report, .Report, .Activate, .Confirm, .Rollback, .Confirm, .Report, .Activate, .Confirm, .Rollback, .Confirm, .Report]
  let files: List[upgrade.UpgradeFileStep] = [.Create, .Initial, .Initial, .Edit, .Edited, .Edited, .Edited, .Edited, .Delete, .Absent, .Absent, .Absent]
  let slots: List[upgrade.UpgradeSlot] = [.A, .A, .A, .B, .B, .A, .A, .A, .B, .B, .A, .A]
  assert [stage.action for stage in twice] == actions
  assert [stage.file_step for stage in twice] == files
  for step in files { assert desk.workstation_file_step_parse(f"{step}") is Ok(_) }
  assert upgrade.upgrade_expected_slots(true) == slots
  let a = {release: "one", root: "vda3", generation: "first"}
  let b = {release: "two", root: "vda4", generation: "second"}
  let observed = [a, a, a, b, b, a, a, a, b, b, a, a]
  upgrade.upgrade_check_generations(observed, true)?
  assert upgrade.upgrade_check_generations(observed[..7], false) is Ok(_)
  assert upgrade.upgrade_check_generations(observed[..11], true) is Err(_)
  assert upgrade.upgrade_check_generations([@observed[..8], a, @observed[9..]], true) is Err(_)
  assert upgrade.upgrade_check_generations([a, a, a, {...b, release: "one"}, b, a, a], false) is Err(_)
}

test workstation_files_require_exact_contents_and_deletion [fs, error] { |ctx|
  let home = test.temp_dir(ctx, name: "workstation-files")?
  assert desk.workstation_file_step(home, .Create, "../outside") is Err(_)
  assert desk.workstation_file_step(home, .Initial, "abc") is Err(_)
  assert desk.workstation_file_step_parse("unknown") is Err(_)
  desk.workstation_file_step(home, .Create, "abc")?
  assert desk.workstation_file_step(home, .Create, "abc") is Err(_)
  desk.workstation_file_step(home, .Initial, "abc")?
  assert desk.workstation_file_step(home, .Edited, "abc") is Err(_)
  desk.workstation_file_step(home, .Edit, "abc")?
  desk.workstation_file_step(home, .Edited, "abc")?
  assert desk.workstation_file_step(home, .Initial, "abc") is Err(_)
  desk.workstation_file_step(home, .Delete, "abc")?
  desk.workstation_file_step(home, .Absent, "abc")?
  assert desk.workstation_file_step(home, .Edited, "abc") is Err(_)
  fp"{home}/workstation-cycle-abc.txt".write("abc-edited")
  assert desk.workstation_file_step(home, .Absent, "abc") is Err(_)
}

test workstation_requires_both_tiles_and_the_whole_monocle [error] {
  let output: desk.Output = {width: 1280, height: 800}
  let browser: desk.Window = {
    app_id: "chromium", id: 2, title: "page", workspace: 1, focused: true,
    visible: true, floating: false, x: 0, y: 28, width: 704, height: 772,
  }
  let terminal = {...browser, id: 1, app_id: "ghostty", focused: false, x: 704, width: 576}
  assert desk.workstation_tiles(output, browser, terminal)
  assert !desk.workstation_tiles(output, {...browser, width: 703}, {...terminal, x: 703, width: 577})
  assert !desk.workstation_tiles(output, browser, {...terminal, x: 703, width: 577})
  assert !desk.workstation_tiles(output, browser, {...terminal, x: 705, width: 575})
  assert !desk.workstation_tiles(output, browser, {...terminal, width: 575})
  assert !desk.workstation_tiles(output, browser, {...terminal, visible: false})
  assert !desk.workstation_tiles(output, {...browser, y: 29, height: 771}, terminal)
  assert !desk.workstation_tiles(output, browser, {...terminal, height: 771})
  assert !desk.workstation_tiles(output, browser, {...terminal, y: 27, height: 773})

  let hidden = {...terminal, visible: false}
  let full = {...browser, width: 1280}
  assert desk.workstation_monocle(output, full, hidden)
  assert !desk.workstation_monocle(output, full, terminal)
  assert !desk.workstation_monocle(output, browser, hidden)
  assert !desk.workstation_monocle(output, {...full, width: 1279}, hidden)
  assert !desk.workstation_monocle(output, {...full, width: 1281}, hidden)
  assert !desk.workstation_monocle(output, {...full, x: 1}, hidden)
  assert !desk.workstation_monocle(output, {...full, focused: false}, hidden)
  assert !desk.workstation_monocle(output, {...full, height: 773}, hidden)
  assert !desk.workstation_monocle(output, {...full, y: 0, height: 800}, hidden)
}
