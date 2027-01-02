##! The loader bundle an installed disk boots, and what early boot decides from the activation record.
use system.activation
use system.container_build
use system.efi
use system.installed_activation
use system.installed_loader
use tests.system.fixtures.efi_stub

pure digest(name: Str) -> Str {
  bytes.from_text(name).sha256().hex()
}

pure generation(name: Str) -> activation.GenerationReceipt {
  installed_activation.installed_generation(digest(f"{name} receipt"), digest(f"{name} kernel"))
}

proc publish(state: Path, name: Str) -> Result[activation.ImageAdmission, Error] {
  let inputs = fp"{state}/../inputs"
  inputs.mkdir()
  fp"{inputs}/{name}.kernel".write(f"{name} kernel")
  fp"{inputs}/{name}.root".write(f"{name} root")
  installed_activation.publish_generation(state, generation(name), fp"{inputs}/{name}.kernel", fp"{inputs}/{name}.root", activation.ACTIVATION_STATE_FORMAT)
}

proc installed_state(ctx: TestContext) -> Result[Path, Error] {
  let state = fp"{test.temp_dir(ctx, name: "installed-activation")?}/generations"
  state.mkdir()
  let first = publish(state, "a")?
  let second = publish(state, "b")?
  activation.activation_install(state, generation("a"), activation.AdmissionPolicy(revision: 1, images: [first, second]))
  state
}

# Run one scenario of tests/system/fixtures/installed_lifecycle.xsh with file-backed devices in place of the disk.
proc require_scenario(ctx: TestContext, scenario: Str, stub: Bytes? = null) {
  let work = test.temp_dir(ctx, name: scenario)?
  let modules = fp"{work}/modules"
  let checkout = fs.cwd()?
  fs.install(p"tests/system/fixtures/installed_disk.xsh", fp"{modules}/system/installed_disk.xsh", 0o644, parents: true)
  let devices = fp"{work}/devices"
  devices.mkdir()
  fp"{devices}/stub.efi".write(stub ?? efi_stub.fixture_stub()?)
  let script = checkout / "tests/system/fixtures/installed_lifecycle.xsh"
  let module_path = f"{modules}:{checkout}"
  let xsh = ctx.xsh_bin
  let result = cd (devices) { run.capture --text XSH_MODULE_PATH=$module_path $xsh $script -- $scenario }?
  assert result.status.ok, f"{scenario}: {result.stderr}"
}

test test_a_bundle_is_activated_confirmed_and_rolled_back [fs, process, env, error] { |ctx| require_scenario(ctx, "activates") }

test test_an_arm64_disk_keeps_its_own_loader_name [fs, process, env, error] { |ctx|
  let stub = efi_stub.fixture_stub(43620)?
  for scenario in ["activates", "candidate-dies-early", "confirm-interrupted", "rollback-interrupted", "other-architecture"] { require_scenario(ctx, scenario, stub) }
}

test test_a_generation_of_another_architecture_changes_nothing [fs, process, env, error] { |ctx| require_scenario(ctx, "other-architecture") }

test test_files_people_saved_stop_an_update [fs, process, env, error] { |ctx| require_scenario(ctx, "saved-files-stop") }

test test_an_update_goes_on_once_saved_files_are_copied [fs, process, env, error] { |ctx| require_scenario(ctx, "saved-files-copied") }

test test_files_saved_in_the_other_slot_are_not_overwritten [fs, process, env, error] { |ctx| require_scenario(ctx, "saved-files-other-slot") }

test test_a_failed_copy_changes_nothing [fs, process, env, error] { |ctx| require_scenario(ctx, "saved-files-no-room") }

test test_an_update_without_room_says_how_much_is_missing [fs, process, env, error] { |ctx| require_scenario(ctx, "no-room") }

test test_copies_of_saved_files_count_as_needed_room [fs, process, env, error] { |ctx| require_scenario(ctx, "no-room-for-copies") }

test test_an_update_that_runs_out_of_room_leaves_nothing_behind [fs, process, env, error] { |ctx| require_scenario(ctx, "runs-out-of-room") }

test test_a_damaged_copy_of_the_running_system_does_not_stop_updates [fs, process, env, error] { |ctx| require_scenario(ctx, "damaged-running-copy") }

test test_saved_files_of_both_slots_get_their_place_at_boot [fs, process, env, error] { |ctx| require_scenario(ctx, "kept-folders") }

test test_an_unreadable_slot_record_does_not_bring_deleted_files_back [fs, process, env, error] { |ctx| require_scenario(ctx, "kept-folders-unreadable-record") }

test test_a_boot_without_room_leaves_saved_files_where_they_are [fs, process, env, error] { |ctx| require_scenario(ctx, "kept-folders-no-room") }

test test_only_root_can_open_the_activation_lock [fs, process, env, error] { |ctx| require_scenario(ctx, "private-lock") }

test test_a_damaged_bundle_changes_nothing [fs, process, env, error] { |ctx| require_scenario(ctx, "damaged-bundle") }

test test_a_bundle_of_another_state_format_changes_nothing [fs, process, env, error] { |ctx| require_scenario(ctx, "other-state-format") }

test test_a_fallback_of_another_state_format_changes_nothing [fs, process, env, error] { |ctx| require_scenario(ctx, "rollback-to-other-state-format") }

test test_a_slot_that_does_not_hold_the_image_is_not_booted [fs, process, env, error] { |ctx| require_scenario(ctx, "damaged-slot") }

test test_the_slot_of_the_live_loader_is_not_overwritten [fs, process, env, error] { |ctx| require_scenario(ctx, "live-slot") }

test test_a_candidate_falls_back_when_every_retained_image_is_damaged [fs, process, env, error] { |ctx| require_scenario(ctx, "fallback-without-images") }

test test_a_candidate_that_dies_before_userspace_boots_only_once [fs, process, env, error] { |ctx| require_scenario(ctx, "candidate-dies-early") }

test test_firmware_that_ignores_boot_next_is_reported [fs, process, env, error] { |ctx| require_scenario(ctx, "variables-ignored") }

test test_firmware_that_lost_a_boot_entry_is_refused_until_one_outlives_a_restart [fs, process, env, error] { |ctx| require_scenario(ctx, "variables-lost") }

test test_a_system_without_firmware_variables_refuses_an_activation [fs, process, env, error] { |ctx| require_scenario(ctx, "variables-absent") }

test test_a_confirmation_cut_before_the_loader_finishes_at_the_next_boot [fs, process, env, error] { |ctx| require_scenario(ctx, "confirm-interrupted") }

test test_only_the_loader_the_firmware_started_is_confirmed [fs, process, env, error] { |ctx| require_scenario(ctx, "confirm-needs-the-started-loader") }

test test_a_boot_that_cannot_be_counted_falls_back [fs, process, env, error] { |ctx| require_scenario(ctx, "uncounted-boot") }

test test_an_interrupted_rollback_finishes_when_it_is_run_again [fs, process, env, error] { |ctx| require_scenario(ctx, "rollback-interrupted") }

test test_one_operation_excludes_every_other [fs, process, env, error] { |ctx| require_scenario(ctx, "one-operation") }

test test_a_loader_command_line_names_its_slot_and_generation [error] {
  let target = installed_loader.LoaderTarget(root_partuuid: "0f0e", generation: "abc")
  let cmdline = installed_loader.loader_cmdline(target)
  assert installed_loader.loader_target(cmdline) == target
  assert installed_loader.loader_target(f"console=ttyS0 {cmdline} LAPUTA_OTHER=1") == target
  assert installed_loader.loader_target("root=PARTUUID=0f0e") == null
  assert installed_loader.loader_target("root=PARTLABEL=LAPUTA_ROOT LAPUTA_INSTALLED_GENERATION=abc") == null
}

test test_every_loader_step_has_its_own_name [error] {
  let steps = [@installed_loader.next_steps(), @installed_loader.replace_steps()]
  let names = [installed_loader.loader_step_name(step) for step in steps]
  assert names.to_set().len() == 8
  for step in steps {
    assert installed_loader.parse_loader_step(installed_loader.loader_step_name(step))? == step
  }
  assert installed_loader.parse_loader_step("reboot") is Err(_)
}

test test_replacing_the_loader_keeps_the_one_it_replaces [fs, time, error] { |ctx|
  for machine in [efi.X64, efi.Aa64] { require_replacement(test.temp_dir(ctx, name: f"esp-{efi.efi_fallback_name(machine)}")?, machine) }
}

proc require_replacement(boot: Path, machine: efi.EfiMachine) {
  let live = fp"{boot}/{efi.efi_fallback_name(machine)}"
  let previous = fp"{boot}/{installed_loader.previous_loader_name}"
  live.write("one")
  fp"{boot}/NEXT.EFI".write("half")
  fp"{boot}/PREVIOUS.NEW".write("half")
  installed_loader.write_next_loader(boot, b"two")
  assert live.read_text()? == "one", "writing the next loader touches the live one"
  installed_loader.promote_next_loader(boot, machine)
  assert live.read_text()? == "two"
  assert previous.read_text()? == "one"

  installed_loader.write_next_loader(boot, b"three")
  installed_loader.promote_next_loader(boot, machine)
  assert live.read_text()? == "three"
  assert previous.read_text()? == "two"
  assert [entry.name for entry in fs.children(boot)?].to_set() == [live.name, "PREVIOUS.EFI"].to_set()
}

test test_generations_differ_when_either_half_differs [error] {
  let base = installed_activation.installed_generation(digest("root"), digest("kernel"))
  assert base == installed_activation.installed_generation(digest("root"), digest("kernel"))
  assert base.id != installed_activation.installed_generation(digest("root"), digest("other")).id
  assert base.id != installed_activation.installed_generation(digest("other"), digest("kernel")).id
}

test test_a_slot_is_unknown_until_it_is_recorded [fs, error] { |ctx|
  let state = test.temp_dir(ctx, name: "slots")?
  let slot = installed_activation.Slot(device: p"/dev/vda4", partuuid: "bbbb", bytes: 1MiB)
  assert installed_activation.slot_generation(state, slot)? == null
  installed_activation.record_slot(state, slot, "abc")
  assert installed_activation.slot_generation(state, slot)? == "abc"
  assert installed_activation.slot_generation(state, {...slot, partuuid: "aaaa"})? == null
}

test test_publishing_again_returns_the_same_admission_and_refuses_damage [fs, time, error] { |ctx|
  let state = installed_state(ctx)?
  assert publish(state, "a")? == publish(state, "a")?
  fp"{state}/images/{generation("a").id}/disk".write("other")
  assert publish(state, "a") is Err(_)
}

test test_boot_follows_the_record_unless_the_operator_chose_a_loader [fs, time, error] { |ctx|
  let state = installed_state(ctx)?
  let a = generation("a").id
  let b = generation("b").id
  let settled = activation.activation_status(state)?
  assert installed_activation.boot_standing(settled, a, a) == installed_activation.Settled
  assert installed_activation.boot_standing(settled, b, b) == installed_activation.Restore(a)
  assert installed_activation.boot_standing(settled, b, a) is installed_activation.Unselected(_)

  activation.activation_stage(state, generation("b"))
  let staged = activation.activation_status(state)?
  assert installed_activation.boot_standing(staged, b, b) == installed_activation.Attempt
  assert installed_activation.boot_standing(staged, a, a) == installed_activation.Unconfirmed(b)
  assert installed_activation.boot_standing(staged, "c", a) is installed_activation.Unselected(_)
}

test test_abandoning_a_candidate_returns_to_the_current_generation [fs, time, error] { |ctx|
  let state = installed_state(ctx)?
  assert activation.activation_abandon(state) is Err(_)
  activation.activation_stage(state, generation("b"))
  activation.activation_abandon(state)
  assert activation.activation_status(state)?.pending == null
  assert activation.activation_status(state)?.current == generation("a")
  assert activation.activation_status(state)?.failure == null

  activation.activation_stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_fall_back(state)
  let abandoned = activation.activation_status(state)?
  assert abandoned.last_operation == activation.ACTIVATION_FELL_BACK
  assert abandoned.current == generation("a")
  assert abandoned.failure == activation.ActivationFailure(generation: generation("b"), attempts: 1)
}

test test_the_retained_fallback_is_staged_and_confirmed_like_any_candidate [fs, time, error] { |ctx|
  let state = installed_state(ctx)?
  assert activation.activation_stage_fallback(state) is Err(_), "a fresh install has no earlier generation"
  activation.activation_stage(state, generation("b"))
  let _ = activation.activation_begin_boot(state)?
  activation.activation_confirm_health(state, generation("b").id)

  activation.activation_stage_fallback(state)
  let staged = activation.activation_status(state)?
  assert staged.pending == generation("a")
  assert staged.current == generation("b")
  assert staged.fallback == generation("a")
  assert staged.last_operation == activation.ACTIVATION_ROLLBACK_STAGED
  let _ = activation.activation_begin_boot(state)?
  activation.activation_confirm_health(state, generation("a").id)
  let returned = activation.activation_status(state)?
  assert returned.current == generation("a")
  assert returned.fallback == generation("b")
}

test test_lifecycle_programs_resolve_every_import_from_their_own_library [fs, process, env, error] { |ctx|
  let overlay = test.temp_dir(ctx, name: "lifecycle-library")?
  container_build.container_install_lifecycle_programs(p".", overlay)
  # The nearest xsht-config.ini adds module roots, so without this one the checkout would supply a missing import.
  fp"{overlay}/xsht-config.ini".write("")
  let library = fp"{overlay}/usr/lib/laputa-lifecycle"
  let xsh = ctx.xsh_bin

  cd (library) {
    for name in ["laputa-generation", "laputa-update"] {
      let result = run.capture --text env f"XSH_MODULE_PATH={library}" $xsh f"{name}.xsh"
      assert result.status.exited_with(2), result.stderr
      assert f"usage: {name} COMMAND" in result.stderr, result.stderr
    }
  }
}
