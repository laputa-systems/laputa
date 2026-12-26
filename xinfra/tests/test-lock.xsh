use infra.lock
use infra.model
use infra.testing
use infra.transport

const full_disk = """#!/bin/sh
trap '' XFSZ
ulimit -f 0
exec """

pure local_hosts() -> List[model.Host] {
  [testing.local_host(), testing.local_xsh_host()]
}

proc refusal(connection: transport.Connection, lock_path: Str) [fs, env, process, time, net, error] -> Str {
  match lock.acquire(connection, lock_path) {
    Ok(held) => f"acquired {held.token}"
    Err(lock.LockError.Contended {holder}) => f"contended {holder}"
    Err(other) => f"failed {other.message}"
  }
}

test only_one_controller_holds_the_lock_at_a_time { |ctx|
  let dir = test.temp_dir(ctx)?
  let lock_dir = f"{dir}/xinfra.lock"
  let connection = transport.connect(testing.local_host())?
  let held = lock.acquire(connection, lock_dir)?
  assert held.token != ""
  if let Err(lock.LockError.Contended {holder}) = lock.acquire(connection, lock_dir) {
    assert held.token in holder
    assert "xinfra controller" in holder
  } else {
    assert false, "a second controller took the lock"
  }

  lock.release(connection, held)
  let again = lock.acquire(connection, lock_dir)?
  assert again.token != held.token
}

test a_lock_is_released_only_with_its_own_token { |ctx|
  let dir = test.temp_dir(ctx)?
  let lock_dir = f"{dir}/xinfra.lock"
  let connection = transport.connect(testing.local_host())?
  let held = lock.acquire(connection, lock_dir)?
  assert lock.release(connection, lock.Held(path: lock_dir, token: "not-the-token")) is Err(_)
  assert lock.inspect(connection, lock_dir)? != null
  lock.release(connection, held)
  assert lock.inspect(connection, lock_dir)? == null
}

test an_operator_can_break_a_stale_lock_by_naming_its_token { |ctx|
  let dir = test.temp_dir(ctx)?
  let lock_dir = f"{dir}/xinfra.lock"
  let connection = transport.connect(testing.local_host())?
  let held = lock.acquire(connection, lock_dir)?
  let holder = lock.inspect(connection, lock_dir)? ?? ""
  let token = holder.fields()[0]
  assert token == held.token
  lock.break_lock(connection, lock_dir, token)
  assert lock.inspect(connection, lock_dir)? == null
}

test an_old_lock_is_never_taken_over { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let lock_dir = f"{dir}/xinfra.lock"
  let connection = transport.connect(testing.local_host())?
  let held = lock.acquire(connection, lock_dir)?
  run touch -d "2001-01-01" $lock_dir
  assert lock.acquire(connection, lock_dir) is Err(_)
  lock.release(connection, held)
}

test a_lock_that_cannot_be_created_is_a_failure_not_contention { |ctx|
  let dir = test.temp_dir(ctx)?
  let blocker = fp"{dir}/blocker"
  blocker.write("x")
  for host in local_hosts() {
    let connection = transport.connect(host)?
    for {target, cause} in [
      {target: f"{dir}/missing/xinfra.lock", cause: "No such file or directory"},
      {target: f"{blocker}/xinfra.lock", cause: "Not a directory"},
      {target: f"{blocker}", cause: "File exists"},
    ] {
      let outcome = refusal(connection, target)
      assert outcome.starts_with("failed "), f"{host.name} {target}: {outcome}"
      assert cause in outcome, f"{host.name} {target}: {outcome}"
    }
  }
}

test an_unwritable_lock_parent_is_a_permission_failure_not_contention { |ctx|
  if user.current()?.uid == 0 {
    test.skip("permissions do not bind root")
    return
  }

  let dir = test.temp_dir(ctx)?
  let sealed = fp"{dir}/sealed"
  sealed.mkdir()
  sealed.chmod(0o500)
  defer { sealed.chmod(0o700) }
  for host in local_hosts() {
    let connection = transport.connect(host)?
    let outcome = refusal(connection, f"{sealed}/xinfra.lock")
    assert outcome.starts_with("failed "), f"{host.name}: {outcome}"
    assert "Permission denied" in outcome, f"{host.name}: {outcome}"
  }
}

test a_full_disk_neither_grants_the_lock_nor_leaves_it_behind { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let bin = fp"{dir}/bin"
  bin.mkdir()
  fp"{bin}/sh".write(f"{full_disk}/bin/sh \"$@\"\n", mode: 0o755)
  fp"{bin}/xsh".write(f"{full_disk}{process.which("xsh")?} \"$@\"\n", mode: 0o755)
  for host in local_hosts() {
    let connection = transport.connect(host)?
    let target = f"{dir}/{host.name}.lock"
    env ({PATH: f"{bin}:{e"PATH"?}"}) {
      let outcome = refusal(connection, target)
      assert outcome.starts_with("failed "), f"{host.name}: {outcome}"
      assert "cannot store its token" in outcome, f"{host.name}: {outcome}"
    }

    assert ! fp"{target}".exists()?, f"{host.name}: an ownerless lock was left behind"
    let held = lock.acquire(connection, target)?
    lock.release(connection, held)
  }
}
