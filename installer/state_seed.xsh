##! Seed the state trees of an installed disk from the generation it installs.
use system.first_boot
use system.installed_state

## Fill the empty STATE filesystem from the root filesystem at ROOT, and apply DOCUMENT, a first-boot document, unless it is null. The format file appears last, so interrupted seeding is never mistaken for usable state.
export proc seed_state(root: Path, state: Path, document: Str?) [fs, error] -> Result[Unit, Error] {
  let seed = fp"{state}/seed"
  seed.mkdir()
  for name in installed_state.installed_state_trees {
    if fp"{root}/{name}".is_dir() ?? false {
      let _ = fs.copy_tree(fp"{root}/{name}", fp"{seed}/{name}")?
    } else {
      fp"{seed}/{name}".mkdir()
    }
  }

  fp"{seed}/var/lib/xsh-pm".remove(missing_ok: true)
  fp"{seed}/format".write(f"{installed_state.installed_state_format}\n")
  if let text = document {
    first_boot.apply(seed, text)
    for owner in first_boot.state_ownership(seed)? {
      fs.set_owner(fp"{seed}/{owner.path}", uid: owner.uid, gid: owner.gid)
    }
  }

  for name in installed_state.installed_state_trees {
    fp"{seed}/{name}".rename(to: fp"{state}/{name}")
  }

  fs.sync_path(state, mode: "filesystem")
  fp"{seed}/format".rename(to: fp"{state}/format")
  seed.remove()
  fs.sync_path(state, mode: "filesystem")
}
