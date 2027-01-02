##! The folders outside the state trees that an update keeps, and what is copied to them from a root slot.
use system.container_build
use system.installed_disk
use system.kept_files

# Every file of the fixture counts as saved by a person: no file has this time.
const image_ns = 0

type Machine = {root: Path, kept: Path, store: Path}

proc machine(ctx: TestContext, name: Str) -> Result[Machine, Error] {
  let work = path.absolute(test.temp_dir(ctx, name:)?)?
  let root = work / "slot"
  for folder in ["root/.ssh", "opt/tool", "srv", "mnt/backup", "usr/local/bin"] { (root / folder).mkdir() }
  (root / "root/.ssh").chmod(0o700)
  (root / "root/.ssh/key").write("a key\n", mode: 0o600)
  (root / "root/notes").write("first notes\n")
  (root / "opt/tool/link").symlink(to: p"/usr/bin/tool")
  Machine(root:, kept: work / "kept", store: work / "saved")
}

proc plan(slot: Machine, generation: Str, copied: Map[Int]) -> Result[kept_files.Takeover, Error] {
  let entries = [entry for name in kept_files.kept_folders for entry in installed_disk.root_entries(slot.root, slot.root / name)?]
  kept_files.takeover(slot.root, generation, slot.kept, entries, image_ns, copied)
}

proc take(slot: Machine, generation: Str) -> Result[kept_files.Takeover, Error] {
  let planned = plan(slot, generation, {})?
  kept_files.take_over(slot.root, planned, slot.kept, slot.store, process.which("cp")?)
  planned
}

proc kept_text(slot: Machine, name: Str) -> Result[Str?, Error] {
  if (slot.kept / name).exists()? { Ok((slot.kept / name).read_text()?) } else { Ok(null) }
}

test test_saved_files_get_their_place_with_owner_and_mode [fs, process, error] { |ctx|
  let slot = machine(ctx, "taken")?
  let _ = take(slot, "a")?
  assert kept_text(slot, "root/.ssh/key")? == "a key\n"
  assert (slot.kept / "root/.ssh/key").metadata()?.mode % 512 == 0o600
  assert (slot.kept / "root/.ssh").metadata()?.mode % 512 == 0o700
  assert (slot.kept / "root").metadata()?.mode % 512 == 0o700, "others can look into root's folder"
  assert (slot.kept / "opt/tool/link").readlink()? == p"/usr/bin/tool"
  assert (slot.kept / "mnt/backup").is_dir()?, "an empty folder is a mount point"
  assert (slot.root / "root/notes").read_text()? == "first notes\n", "the slot was changed"
  assert ! (slot.kept / ".partial").exists()?
  assert (slot.kept / "usr/local/bin").is_dir()?
  assert slot.kept.metadata()?.mode % 512 == 0o700, "others can read the names of root's files"
}

test test_deleted_and_edited_files_stay_as_the_person_left_them [fs, process, error] { |ctx|
  let slot = machine(ctx, "left-alone")?
  let _ = take(slot, "a")?
  (slot.kept / "root/.ssh/key").remove()
  (slot.kept / "opt/tool").remove()
  (slot.kept / "root/notes").write("my edit\n")
  for _ in range(2) { assert ! take(slot, "a")?.changed }
  assert kept_text(slot, "root/.ssh/key")? == null, "a deleted file came back"
  assert ! (slot.kept / "opt/tool").exists()?
  assert kept_text(slot, "root/notes")? == "my edit\n"
  assert ! slot.store.exists()?
}

test test_only_what_is_new_in_a_slot_is_copied_later [fs, process, error] { |ctx|
  let slot = machine(ctx, "later")?
  let _ = take(slot, "a")?
  (slot.kept / "root/.ssh/key").remove()
  (slot.root / "root/later").write("later\n")
  (slot.root / "opt/tool/new").write("new\n")
  assert take(slot, "a")?.files == [p"root/later", p"opt/tool/new"]
  assert kept_text(slot, "root/later")? == "later\n"
  assert kept_text(slot, "opt/tool/new")? == "new\n"
  assert kept_text(slot, "root/.ssh/key")? == null
}

test test_the_last_change_of_a_file_gets_its_place_and_the_other_is_put_aside [fs, process, time, error] { |ctx|
  let slot = machine(ctx, "clash")?
  let _ = take(slot, "a")?
  (slot.kept / "root/notes").write("edited in b\n")
  (slot.root / "opt/tool/link").remove()
  (slot.root / "opt/tool/link").symlink(to: p"/usr/bin/newer")
  (slot.root / "root/notes").write("then edited in a\n")
  let first = take(slot, "a")?
  assert first.newer == [p"root/notes", p"opt/tool/link"] and first.clashes == []
  assert kept_text(slot, "root/notes")? == "then edited in a\n"
  assert (slot.kept / "opt/tool/link").readlink()? == p"/usr/bin/newer"
  assert (slot.store / "kept/root/notes").read_text()? == "edited in b\n"

  (slot.root / "root/notes").write("edited in a again\n")
  time.sleep(20ms)
  (slot.kept / "root/notes").write("and last in b\n")
  let second = take(slot, "a")?
  assert second.newer == [] and second.clashes == [p"root/notes"]
  assert kept_text(slot, "root/notes")? == "and last in b\n"
  assert (slot.store / "a/root/notes").read_text()? == "edited in a again\n"
  assert ! take(slot, "a")?.changed
  assert ! (slot.kept / ".partial").exists()?
}

test test_a_file_that_this_boot_copied_competes_with_the_time_of_its_change [fs, process, time, error] { |ctx|
  let slot = machine(ctx, "same-boot")?
  let first = take(slot, "b")?
  let older = first.taken.get("root/notes")?
  time.sleep(20ms)
  (slot.root / "root/notes").write("later in a\n")
  time.sleep(20ms)
  (slot.kept / "root/notes").write("first notes\n")
  assert plan(slot, "a", {})?.clashes == [p"root/notes"]
  assert plan(slot, "a", {"root/notes": older})?.newer == [p"root/notes"]
}

test test_a_kept_folder_that_is_a_link_is_named_and_not_counted_as_copied [fs, process, error] { |ctx|
  let slot = machine(ctx, "link")?
  (slot.root / "opt").remove()
  (slot.root / "home/opt").mkdir()
  (slot.root / "home/opt/tool").write("elsewhere\n")
  (slot.root / "opt").symlink(to: slot.root / "home/opt")
  for _ in range(2) {
    let taken = take(slot, "a")?
    assert taken.links == [p"opt"] and ! ("opt" in taken.taken)
  }
  assert (fs.children(slot.kept / "opt")? |> collect).is_empty()
}

test test_a_folder_that_became_a_file_does_not_stop_the_rest [fs, process, error] { |ctx|
  let slot = machine(ctx, "blocked")?
  kept_files.create_kept_folders(slot.kept)
  (slot.kept / "root/.ssh").write("not a folder\n")
  assert take(slot, "a")?.clashes == [p"root/.ssh/key"]
  assert kept_text(slot, "root/.ssh")? == "not a folder\n"
  assert kept_text(slot, "root/notes")? == "first notes\n"
  assert (slot.store / "a/root/.ssh/key").read_text()? == "a key\n"
}

test test_a_cut_copy_starts_again [fs, process, error] { |ctx|
  let slot = machine(ctx, "cut")?
  (slot.kept / ".partial/root").mkdir()
  (slot.kept / ".partial/root/notes").write("fir")
  # The last cut came after some files had their places and before that was recorded.
  (slot.kept / "opt/tool").mkdir()
  (slot.kept / "opt/tool/link").symlink(to: p"/usr/bin/tool")
  let _ = take(slot, "a")?
  assert kept_text(slot, "root/notes")? == "first notes\n"
  assert ! slot.store.exists()?
}

test test_two_slots_fill_the_same_folders [fs, process, error] { |ctx|
  let slot = machine(ctx, "two")?
  let _ = take(slot, "a")?
  (slot.root / "root/second").write("second\n")
  let _ = take(slot, "b")?
  assert kept_text(slot, "root/second")? == "second\n"
  assert kept_text(slot, "root/notes")? == "first notes\n"
  assert ! slot.store.exists()?, "equal files are no clash"
  kept_files.forget_others(slot.kept, ["b"])
  assert kept_files.taken_from(slot.kept, "a")?.len() == 0
  assert kept_files.taken_from(slot.kept, "b")?.len() > 0
}

type BindReport = {notices: List[Str], notes: Str, own: Str, linked: Str, saved: Str, local: Bool, disk: Bool, backup_in_state: Bool}

test test_a_disk_mounted_in_a_kept_folder_is_not_part_of_the_state [fs, process, error] { |ctx|
  let work = path.absolute(test.temp_dir(ctx, name: "bind")?)?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let output = work / "report.json"
  let fixture = p"tests/system/fixtures/kept_bind.xsh".resolve()?
  let status = linux.run_in_namespaces(
    process.command_argv(ctx.xsh_bin, ["xsh", fixture, "--", work / "base"], fs.cwd()?, {XSH_MODULE_PATH: fs.cwd()?.display()}, stdout: output),
    unshare: ["user", "mnt"],
    map_root_user: true,
    propagation: "private",
  )?
  assert status.ok
  assert json.read(output)?.require(BindReport)? == BindReport(notices: ["not kept yet, still the running system's own: /opt", "/srv is the running system's own and the next update does not keep it: it is not a folder"], notes: "kept\n", own: "the slot's\n", linked: "behind a link\n", saved: "saved\n", local: true, disk: true, backup_in_state: false)
}

test test_an_image_with_files_in_a_kept_folder_is_refused [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "image-root")?
  for folder in ["root", "opt", "usr/local/bin"] { (root / folder).mkdir() }
  container_build.container_require_empty_kept_folders(root)
  (root / "usr/local/bin/tool").write("shipped\n")
  match container_build.container_require_empty_kept_folders(root) {
    Ok(_) => fail "the bind would hide /usr/local/bin/tool"
    Err(problem) => assert "/usr/local/bin/tool" in problem.message, problem.message
  }
}
