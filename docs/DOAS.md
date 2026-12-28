# Becoming root

The candidate installs `doas` without a setuid bit. It runs a command as root, or as another user, by asking the `doas` service, which runs as root
under xinit. The program and its service are [`packages/laputa-doas`](../packages/laputa-doas), written in XSH.

```text
doas (the user) -- /run/doas.sock --> service.xsh --> request.xsh, one for each request --> start.xsh --> the command
```

- `doas` has no privileges. It sends the command, its standard streams and its directory, shows the password prompt, and ends as the command ended.
- `service.xsh` accepts connections and reads nothing from them.
- `request.xsh` decides, checks the password, and stays until the command ends.
- `start.xsh` becomes the user and starts the command.

## Who may ask

The socket belongs to the group `wheel`, so other users can't reach the service, whatever the policy says about them. The kernel tells the service who connected: the process, the user, and the groups
that the process holds, which can differ from those in `/etc/group`.

A confined program can't become another user, as it couldn't with a setuid program: one that has given up new privileges,
or that is in another user or mount namespace.

## Policy

`/etc/doas.conf` holds rules in the form of OpenBSD's `doas.conf`, and the last one that matches decides:

```text
permit|deny [nopass] user|:group [as user] [cmd program [args word ...]]
```

`cmd` is compared with the word as it was typed; `args` without words allows none. A `#` starts a comment. There are no quotes, no variables, and no `persist`, `keepenv`, `setenv` or
`nolog`. One line that isn't understood makes the whole file wrong. Then nothing is permitted, and neither is it if somebody other than root can change the file.
`doas -C FILE COMMAND` says what a file answers for the user who runs it.

[The installer](INSTALLER.md) writes the policy of a system with a password. Without one, members of `wheel` need none.

## Password

The password is that of the user who asks, as `login` takes it. `doas` reads it from the terminal of its session, whatever the standard streams are, and
the service compares it with `/etc/shadow`. After a wrong one the service waits 2 seconds and ends the request. Nothing is remembered: each command asks again. Several requests can try passwords at the same time, so this slows guessing down but doesn't stop it.

## The command

| Part | What the command gets |
|---|---|
| Environment | `PATH`, `HOME`, `USER`, `LOGNAME`, `SHELL`, `TERM`, and `DOAS_USER` with the name of the user who asked. Nothing else of the caller's. |
| Program | A name without a slash is looked up in the system's directories, not in the caller's `PATH`. |
| Streams and directory | Those of `doas`. |
| Terminal | One of its own when `doas` runs in the foreground of a terminal, and none otherwise. It can't type into the caller's terminal, and the caller's other programs can't read what it asks for. |
| Control group | The command joins the caller’s cgroup v2 group and verifies membership before execution. An unreadable, missing or inaccessible group prevents execution. The request handler stays with the service. |
| Limits and mask | Those of the `doas` service, not of the caller. |

If `doas` ends early, the command gets `TERM`. If the service is stopped, commands that run go on.

A user other than root can have 32 commands of `doas` running at a time, and all users together 64. The service itself stays out of the caller's control group, which the caller may be able to freeze.

The log of the service, `/var/log/doas/current`, has a line for each request with the user, the process and the program, but no arguments, because they can hold secrets.

## Checks

[The tests](../tests/system/doas.xsh) cover the policy and the command line. `guest/doas-qualification.xsh` runs in the [desktop proof](TINYLAND.md) and covers identities, terminals, refusals and ends.
`tests/integration/workstation_doas.xsh` attacks the policy that the installer writes.
