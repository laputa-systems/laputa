##! Reading host state. Every observation is a fresh read through the
##! transport; nothing is cached, so no read can outlive a mutation. An
##! observation never mutates.

use infra.fact
use infra.model
use infra.probe
use infra.scripts
use infra.transport

pure unreadable(cause: fact.Cause, detail: Str) -> fact.Unreadable {
  fact.Unreadable(cause:, detail:)
}

pure report(execution: transport.Execution) -> Result[Str, fact.Unreadable] {
  guard execution.code == 0 else {
    let stderr = execution.stderr.utf8() ?? "(stderr is not text)"
    return Err(unreadable(.Unavailable, f"exit {execution.code}: {stderr.trim()}"))
  }

  if let Ok(text) = execution.stdout.utf8() {
    Ok(text)
  } else {
    Err(unreadable(.Malformed, "the report is not valid UTF-8"))
  }
}

proc read(connection: transport.Connection, operation: scripts.Operation, args: List[Str]) [fs, process, net, error] -> Result[transport.Execution, transport.TransportError] {
  transport.exec(connection, operation, args, privileged: connection.escalate_reads)
}

## The state of one path as the host reports it.
export proc path_state(connection: transport.Connection, target: Str) [fs, process, net, error] -> Result[fact.PathState, transport.TransportError] {
  let execution = read(connection, .PathState, [target])?
  match report(execution) {
    Ok(text) => Ok(probe.path_fact(text))
    Err(reason) => Ok(.Unseen(reason))
  }
}

proc package_state(connection: transport.Connection, spec: model.PackageSpec) [fs, process, net, error] -> Result[fact.PackageState, transport.TransportError] {
  let wanted = if spec.constraint == null { "" } else { spec.constraint.version }
  let execution = read(connection, .PackageState, [spec.name, wanted])?
  match report(execution) {
    Ok(text) => Ok(probe.package_fact(text))
    Err(reason) => Ok(.PackageUnseen(reason))
  }
}

proc accounts(connection: transport.Connection) [fs, process, net, error] -> Result[probe.AccountsState, transport.TransportError] {
  let execution = read(connection, .AccountsState, [])?
  match report(execution) {
    Ok(text) => Ok(probe.accounts(text))
    Err(reason) => Ok(.AccountsUnseen(reason))
  }
}

proc service_state(connection: transport.Connection, spec: model.ServiceSpec) [fs, process, net, error] -> Result[fact.ServiceState, transport.TransportError] {
  match spec.adapter {
    model.OpenRc => {
      let execution = read(connection, .ServiceState, [spec.name, spec.runlevel])?
      match report(execution) {
        Ok(text) => Ok(probe.service_fact(text))
        Err(reason) => Ok(.ServiceUnseen(reason))
      }
    }
    model.Xinit => {
      let execution = read(connection, .XinitServiceState, [spec.name])?
      match report(execution) {
        Ok(text) => Ok(probe.xinit_service_fact(text))
        Err(reason) => Ok(.ServiceUnseen(reason))
      }
    }
  }
}

proc guard_state(connection: transport.Connection, invocation: model.Invocation) [fs, process, net, error] -> Result[fact.GuardState, transport.TransportError] {
  let execution = match invocation {
    model.Argv(argv) => read(connection, .RunArgv, argv)?
    model.Shell(text) => read(connection, .RunShell, [text])?
  }
  Ok(.Exited(execution.code))
}

## Read the fact a resource's spec is compared with.
export proc observe(connection: transport.Connection, spec: model.Spec) [fs, process, net, error] -> Result[fact.Fact, transport.TransportError] {
  match spec {
    model.Directory(directory) => Ok(.OnPath(path_state(connection, directory.path)?))
    model.File(file) => Ok(.OnPath(path_state(connection, file.path)?))
    model.Link(link) => Ok(.OnPath(path_state(connection, link.path)?))
    model.Package(package) => Ok(.OnPackage(package_state(connection, package)?))
    model.PackageIndex(_) => Ok(fact.Nothing)
    model.GroupAccount(account_group) => {
      match accounts(connection)? {
        probe.AccountsFound(found) => Ok(.OnGroup(probe.group_fact(found, account_group.name)))
        probe.AccountsUnseen(reason) => Ok(.OnGroup(.GroupUnseen(reason)))
      }
    }
    model.UserAccount(account) => {
      match accounts(connection)? {
        probe.AccountsFound(found) => Ok(.OnUser(probe.user_fact(found, account.name)))
        probe.AccountsUnseen(reason) => Ok(.OnUser(.UserUnseen(reason)))
      }
    }
    model.Service(service) => Ok(.OnService(service_state(connection, service)?))
    model.Exec(command) => {
      match command.guard {
        model.Creates(target) => Ok(.OnPath(path_state(connection, target)?))
        model.SkipIf(invocation) => Ok(.OnGuard(guard_state(connection, invocation)?))
        model.OnlyIf(invocation) => Ok(.OnGuard(guard_state(connection, invocation)?))
        model.Always => Ok(fact.Nothing)
        model.OnChange => Ok(fact.Nothing)
      }
    }
  }
}

## The owed runs recorded on a host, read without mutating it.
export proc owed_state(connection: transport.Connection, path: Str) [fs, process, net, error] -> Result[fact.OwedState, transport.TransportError] {
  let execution = read(connection, .ReadOwed, [path])?
  match report(execution) {
    Ok(text) => Ok(probe.owed_fact(text))
    Err(reason) => Ok(.OwedUnseen(reason))
  }
}

## The tools a host has and the authority it runs as, for `doctor`.
export proc capabilities(connection: transport.Connection) [fs, process, net, error] -> Result[probe.Capabilities, transport.TransportError] {
  let execution = transport.exec(connection, .Capabilities)?
  guard execution.code == 0 else {
    return Err(transport.TransportError.Abnormal(f"the capability probe exited {execution.code}"))
  }

  match execution.stdout.utf8() {
    Err(_) => Err(transport.TransportError.Abnormal("the capability report is not valid UTF-8"))
    Ok(text) => {
      match probe.capabilities(text) {
        Ok(found) => Ok(found)
        Err(error) => Err(transport.TransportError.Abnormal(error.message))
      }
    }
  }
}
