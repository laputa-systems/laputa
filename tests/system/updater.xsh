##! An installed machine updates from static storage: one download for an ordinary update, a way on after every fault, and no change when the head is not fit.
use tests.system.fixtures.efi_stub

# Run one scenario of tests/system/fixtures/installed_update.xsh with file-backed devices in place of the disk.
proc require_scenario(ctx: TestContext, scenario: Str) {
  let work = test.temp_dir(ctx, name: scenario)?
  let modules = fp"{work}/modules"
  let checkout = fs.cwd()?
  fs.install(p"tests/system/fixtures/installed_disk.xsh", fp"{modules}/system/installed_disk.xsh", 0o644, parents: true)
  let machine = fp"{work}/machine"
  machine.mkdir()
  fp"{machine}/stub.efi".write(efi_stub.fixture_stub()?)
  let script = checkout / "tests/system/fixtures/installed_update.xsh"
  let module_path = f"{modules}:{checkout}"
  let xsh = ctx.xsh_bin
  let result = cd (machine) { run.capture --text XSH_MODULE_PATH=$module_path $xsh $script -- $scenario $checkout $xsh }?
  assert result.status.ok, f"{scenario}: {result.stderr}"
}

test test_an_update_takes_one_download_and_can_be_named_again [fs, process, env, error] { |ctx| require_scenario(ctx, "updates") }

test test_a_download_goes_on_after_faults [fs, process, env, error] { |ctx| require_scenario(ctx, "faults") }

test test_a_damaged_copy_is_replaced_by_the_next_one [fs, process, env, error] { |ctx| require_scenario(ctx, "second-copy") }

test test_an_interrupted_download_goes_on [fs, process, env, error] { |ctx| require_scenario(ctx, "interrupted") }

test test_without_its_delta_the_whole_release_is_taken [fs, process, env, error] { |ctx| require_scenario(ctx, "whole-release") }

test test_a_damaged_image_is_not_a_base [fs, process, env, error] { |ctx| require_scenario(ctx, "damaged-image") }

test test_old_heads_change_nothing [fs, process, env, error] { |ctx| require_scenario(ctx, "old-heads") }

test test_an_update_is_refused_before_it_is_downloaded [fs, process, env, error] { |ctx| require_scenario(ctx, "refusals") }

test test_an_expired_first_copy_does_not_stop_an_update [fs, process, env, error] { |ctx| require_scenario(ctx, "without-first-copy") }

test test_a_new_key_epoch_ends_a_theft [fs, process, env, error] { |ctx| require_scenario(ctx, "theft") }

test test_an_old_client_goes_through_the_release_between [fs, process, env, error] { |ctx| require_scenario(ctx, "between") }

test test_a_release_that_never_ran_stays_on_offer [fs, process, env, error] { |ctx| require_scenario(ctx, "never-ran") }

test test_damaged_state_is_replaced_or_named [fs, process, env, error] { |ctx| require_scenario(ctx, "damaged-state") }

test test_a_bad_start_does_not_spoil_the_next_copy [fs, process, env, error] { |ctx| require_scenario(ctx, "bad-start") }

test test_downloaded_parts_need_no_more_room [fs, process, env, error] { |ctx| require_scenario(ctx, "room") }

test test_without_a_network_nothing_is_refused [fs, process, env, error] { |ctx| require_scenario(ctx, "offline") }
