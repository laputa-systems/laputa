##! Which files of a root slot people saved there, and the copies that an update waits for.
use system.saved_files

const image_ns = 1700000000000000000

pure shipped(path: Path, kind: Str, inode: Int) -> saved_files.RootEntry {
  saved_files.RootEntry(path:, kind:, changed_ns: image_ns, inode:)
}

pure touched(path: Path, kind: Str, inode: Int) -> saved_files.RootEntry {
  saved_files.RootEntry(path:, kind:, changed_ns: image_ns + 1, inode:)
}

test test_an_untouched_root_holds_nothing_of_a_person [error] {
  let entries = [shipped(p"opt", "dir", 11), shipped(p"usr", "dir", 12), shipped(p"usr/tool", "file", 13)]
  assert saved_files.saved_entries(entries, image_ns) == []
}

test test_new_and_changed_files_are_named_and_a_new_folder_stands_for_its_contents [error] {
  let entries = [
    touched(p"root", "dir", 11),
    touched(p"root/.ssh", "dir", 40),
    touched(p"root/.ssh/deep", "dir", 41),
    touched(p"root/.ssh/deep/key", "file", 42),
    touched(p"root/link", "symlink", 43),
    touched(p"root/agent", "socket", 44),
    touched(p"usr", "dir", 12),
    touched(p"usr/settings", "file", 13),
    shipped(p"usr/tool", "file", 14),
    touched(p"mnt", "dir", 45),
  ]
  assert saved_files.saved_entries(entries, image_ns) == [p"root/.ssh", p"root/link", p"usr/settings", p"mnt"]
}

test test_a_file_that_took_a_deleted_files_inode_is_named [error] {
  let entries = [shipped(p"usr", "dir", 11), touched(p"usr/mine", "file", 12), shipped(p"usr/tool", "file", 13)]
  assert saved_files.saved_entries(entries, image_ns) == [p"usr/mine"]
}

proc fixture_root(ctx: TestContext) -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "root")?
  (root / "root/.ssh").mkdir()
  (root / "root/.ssh").chmod(0o700)
  (root / "root/.ssh/key").write("key\n")
  (root / "root/-notes").write("notes\n")
  (root / "root/link").symlink(to: p"nowhere")
  root
}

const names = [p"root/.ssh", p"root/-notes", p"root/link"]

test test_a_copy_counts_until_the_file_changes [fs, process, error] { |ctx|
  let root = fixture_root(ctx)?
  let store = fp"{test.temp_dir(ctx, name: "store")?}/saved"
  let generation = "0123456789abcdef"
  assert saved_files.without_copy(root, names, store, generation)? == names

  let first = saved_files.copy_saved(root, names, store, generation)?
  assert first == store / "0123456789ab"
  assert (first / "root/.ssh/key").read_text()? == "key\n"
  assert (first / "root/link").readlink()? == p"nowhere"
  assert (first / "root/.ssh").metadata()?.mode % 512 == 0o700
  assert store.metadata()?.mode % 512 == 0o700
  assert saved_files.without_copy(root, names, store, generation)? == []
  assert saved_files.without_copy(root, names, store, "another generation")? == names

  (root / "root/.ssh/key").write("new\n")
  assert saved_files.without_copy(root, names, store, generation)? == [p"root/.ssh"]
  let second = saved_files.copy_saved(root, [p"root/.ssh"], store, generation)?
  assert second == store / "0123456789ab-2"
  assert (first / "root/.ssh/key").read_text()? == "key\n"
  assert saved_files.without_copy(root, names, store, generation)? == []
  (root / "root/.ssh/key").chmod(0o600)
  assert saved_files.without_copy(root, names, store, generation)? == [p"root/.ssh"]
}

test test_what_a_cut_copy_left_is_not_taken_for_a_copy [fs, process, error] { |ctx|
  let root = fixture_root(ctx)?
  let store = test.temp_dir(ctx, name: "store")?
  (store / ".partial/root").mkdir()
  (store / ".partial/root/-notes").write("no")
  assert saved_files.without_copy(root, names, store, "0123456789abcdef")? == names
  let copy = saved_files.copy_saved(root, names, store, "0123456789abcdef")?
  assert (copy / "root/-notes").read_text()? == "notes\n"
  assert ! (store / ".partial").exists()?
}
