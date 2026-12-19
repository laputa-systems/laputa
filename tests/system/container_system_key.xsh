##! Cached QEMU disk images are keyed on every checkout tool the image build runs.
use system.container_build
use system.profile as system_profile
use system.types

const FIXTURE_DIGEST = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

type KeyFixture = {plan: Path, manifest: Path, profile: types.SystemProfile, root: Path}

proc key_fixture(ctx: TestContext) -> Result[KeyFixture, Error] {
  let profile = system_profile.load_system_profile("qemu-tinyland-ghostty", p"profiles")?
  let work = test.temp_dir(ctx, name: "system-key-work")?
  let plan = fp"{work}/build-plan.json"
  let manifest = fp"{work}/generation.json"
  plan.write(json.encode({nodes: [{name: profile.kernel_package, artifact_key: FIXTURE_DIGEST}]})?)
  manifest.write(json.encode({generation_sha256: FIXTURE_DIGEST})?)

  let root = test.temp_dir(ctx, name: "system-key-checkout")?
  for tool in container_build.container_image_tools(root) {
    tool.path.parent.mkdir()
    tool.path.write("original\n")
  }

  {plan, manifest, profile, root}
}

# Every tool the build runs is listed, and changing any one of them changes the key that names the cached images.
test test_system_key_changes_with_each_image_tool [fs, error] { |ctx|
  let fixture = key_fixture(ctx)?
  let tools = container_build.container_image_tools(fixture.root)
  let names = [tool.name for tool in tools]
  for expected in ["mkfs.ext4", "mkfs.vfat", "fat-put"] {
    assert expected in names, f"image tools omit {expected}"
  }

  let before = container_build.container_system_key(fixture.plan, fixture.manifest, fixture.profile, fixture.root)?
  for tool in tools {
    tool.path.write("changed\n")
    let after = container_build.container_system_key(fixture.plan, fixture.manifest, fixture.profile, fixture.root)?
    assert after != before, f"changing {tool.name} left the system key unchanged"
    tool.path.write("original\n")
  }
}

# The image build reaches its checkout tools only through the accessors the key lists, so no tool can be added to the build alone.
test test_image_build_runs_only_keyed_checkout_tools [fs, error] {
  let source = p"system/container_build.xsh".read_text()?
  let tools_listing = source.split("export pure container_image_tools")[1].split("\n}\n")[0]
  let build = source.split("proc container_build_images")[1].split("\n}\n")[0]

  assert ! (".xsh\"" in build), "container_build_images names a tool file directly"
  let accessors = build.split("container_tool_")
  assert accessors.len() >= 4, "container_build_images no longer runs its tools through accessors"
  for tail in accessors[1..] {
    let accessor = "container_tool_" + tail.split("(")[0]
    assert accessor in tools_listing, f"{accessor} runs in the image build but is missing from the system key"
  }
}
