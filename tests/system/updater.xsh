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
