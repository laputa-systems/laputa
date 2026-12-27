##! Seed the state trees of an installed disk from the generation it installs.
use desktop_account
use system.activation
use system.first_boot
use system.installed_state
use time_zone

## Fill the empty STATE filesystem from the root filesystem at ROOT, and apply DOCUMENT, a first-boot document, PASSWORD, the hash of the desktop user's password, ZONE, a time zone, and BOOT_HOOKS, a directory of programs that rc.boot runs from /etc/rc.d, unless they are null. The format file appears last, so interrupted seeding is never mistaken for usable state.
export proc seed_state(root: Path, state: Path, document: Str?, password: Str? = null, zone: Str? = null, boot_hooks: Path? = null) [fs, error] -> Result[Unit, Error] {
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
  fp"{seed}/format".write(f"{activation.ACTIVATION_STATE_FORMAT}\n")
  if let text = document {
    first_boot.apply(seed, text)
    for owner in first_boot.state_ownership(seed)? {
      fs.set_owner(fp"{seed}/{owner.path}", uid: owner.uid, gid: owner.gid)
    }
  }

  if let hash = password { desktop_account.set_password(seed, hash) }
  if let name = zone { time_zone.set_zone(seed, name) }

  if let hooks = boot_hooks {
    for hook in fs.children(hooks)? {
      fs.install(hook.path, fp"{seed}/etc/rc.d/{hook.name}", 0o755)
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
