# Becoming root

The candidate installs `doas` without a setuid bit. It runs a command as root, or as another user, by asking the `doas` service, which runs as root
under xinit. The program and its service are [`packages/laputa-doas`](../packages/laputa-doas), written in XSH.

```text
doas (the user) ------- /run/doas.sock --------> service.xsh --> request.xsh, one for each request --> start.xsh --> the command
unlock.xsh (the user) - /run/doas-unlock.sock -> service.xsh --> request.xsh, one for each request --> yes or no
```

- `doas` has no privileges. It sends the command, its standard streams and its directory, shows the password prompt, and ends as the command ended.
- `service.xsh` accepts connections and reads nothing from them.
- `request.xsh` decides, checks the password, and stays until the command ends.
- `start.xsh` becomes the user and starts the command.
- `unlock.xsh` asks for the screen lock whether a password is that of the user who runs it. The policy has no part in the answer.

## Who may ask

The socket belongs to the group `wheel`, so other users can't reach the service, whatever the policy says about them. The kernel tells the service who connected: the process, the user, and the groups
that the process holds, which can differ from those in `/etc/group`.

A confined program can't become another user or ask about a password. The service refuses a caller unless every thread of it has the same capability bounding set,
the same no-new-privileges flag, the same seccomp filters, the same namespaces and the same root directory as the service itself. If it can't read one of them, it refuses too.
An unprivileged program can't take up a Landlock domain without giving up new privileges, so that is refused as well. A domain that a privileged program entered
without that flag has no mark in `/proc`, and neither have the securebits that only a privileged program can set. The service notices neither.

The service looks once, when the request arrives. What a program does to its threads before or after that doesn't count, so a program has to confine all of itself
before it runs what it doesn't trust.

## Policy

`/etc/doas.conf` holds rules in the form of OpenBSD's `doas.conf`, and the last one that matches decides:

```text
permit|deny [nopass] user|:group [as user] [cmd program [args word ...]]
```

After `/etc/doas.conf` come the files `/etc/doas.d/*.conf` in the order of their names, as if they were its last lines.

`cmd` is compared with the word as it was typed; `args` without words allows none. A `#` starts a comment. There are no quotes and no variables. The options `persist`, `keepenv`,
`nolog` and `setenv { ... }` of other versions are accepted, so that a policy which has them keeps its meaning, but do nothing: each command asks again, gets no variables of the caller and is logged.
One line that isn't understood makes the whole policy wrong. Then nothing is permitted, and neither is it if somebody other than root can change one of the files or the directory `/etc/doas.d`.
The log says which file and line. Commands wait for a corrected policy, but the screen lock doesn't.
`doas -C FILE COMMAND` says what a file answers for the user who runs it.

[The installer](INSTALLER.md) writes the policy of a system with a password. Without one, members of `wheel` need none.

## Password

The password is that of the user who asks, as `login` takes it. `doas` reads it from the terminal of its session, whatever the standard streams are, and
the service compares it with `/etc/shadow`. After a wrong one the service waits 2 seconds and ends the request. Nothing is remembered: each command asks again. Several requests can try passwords at the same time, so this slows guessing down but doesn't stop it.

## The command

| Part | What the command gets |
|---|---|
| Environment | `PATH`, `HOME`, `USER`, `LOGNAME`, `SHELL`, `TERM`, and `DOAS_USER` with the name of the user who asked. Nothing else of the caller's. |
| Program | A name without a slash is looked up in the system's directories, not in the caller's `PATH`. Otherwise the name has to start with a slash. |
| Streams and directory | Those of `doas`. |
| Terminal | One of its own when `doas` runs in the foreground of a terminal, and none otherwise. It can't type into the caller's terminal. `doas` holds the other end, so the user's other programs can read and change what passes through it, the password included, as they can with any terminal of that user. |
| Control group | The command joins the caller’s cgroup v2 group and verifies membership before execution. An unreadable, missing or inaccessible group prevents execution. The request handler stays with the service. |
| Limits and mask | Those of the `doas` service, not of the caller. |

If `doas` ends early, the command gets `TERM`. A command that ignores it goes on. If the service stops, restarts or crashes, commands that run go on, and their `doas` still learns how they end.

If the service can't run, nobody becomes root through it, and the system can't repair itself from inside. Keeping a new generation
[takes a command as root](INSTALLER.md), so one whose service doesn't start isn't kept, and the next boot returns to the earlier one. If a generation that was kept loses its service, repair the disk from another system.

A user other than root can have 32 commands of `doas` running at a time, and these users together 64. Root is never refused. Questions of the screen lock count apart, 8 for each user, so commands can't keep it closed. A program of the same user that keeps asking such questions can: the lock then refuses the right password until that program ends. The service itself stays out of the caller's control group, which the caller may be able to freeze.

The log of the service, `/var/log/doas/current`, has a line for each request that arrives, with the user, the process and the program, but no arguments, because they can hold secrets. A long program name is cut. A wrong password at the screen lock has a line too.

## Checks

[The tests](../tests/system/doas.xsh) cover the policy and the command line. `guest/doas-qualification.xsh` runs in the [desktop proof](TINYLAND.md) and covers identities, terminals, refusals and ends.
`tests/integration/workstation_doas.xsh` attacks the policy that the installer writes, asks from confined programs, and restarts and kills the service while commands run.
