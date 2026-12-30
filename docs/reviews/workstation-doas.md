# Review of laputa-doas for the Workstation (U5)

**Not approved for promotion of this candidate for gate U5.** Three blockers are open: B1, B2 and B3 below.

Reviewer: independent agent review (Claude Opus), no part in the implementation. Date: 2026-12-30.
Ticket: LAP-253. Issue: [#315](https://github.com/laputa-systems/laputa/issues/315). Candidate: [#286](https://github.com/laputa-systems/laputa/pull/286).

## Candidate

| Input | Value | Checked by the reviewer |
| --- | --- | --- |
| Laputa revision | `f3af429045f208a42486b2ddf004008f537632fd` | yes, the reviewed checkout |
| XSH revision | `a8516f74b31f8fff0d319269da0f8411634a0184` | source read at this revision; the stamp of the x86-64 host tools matches the archive hash in `ci/xsh-release.sums` |
| Artifact `laputa-doas-1-3` | `99a4998a02c9bee3d25cfa9b8eb9267da2a2eaba4d7abfca39315badacacdc71` | its seven programs and its service file are byte for byte those of the candidate |
| Closure generation | `e5edc095b572d38b7a63b0687ad5ee13f731e1ef1c6561837ee5d65d5fa62b4e` | recorded in the build's `generation.json`, not recomputed |
| Build plan | `c836557d34a7bf398dd378980aec4dab7bbf32823dbcb5c6ca12e70e7d5c4865` | the `plan_sha256` field in the plan, not recomputed; it is not the hash of the file |
| Image build | `fdda1d3ec26345691221235aa1c2512aee4941c21a939fb7f8e91bd430bebb51` | name of the build directory, not rebuilt |

## Trust boundaries

- **Caller to service.** `/run/doas.sock` is `root:wheel` with mode 0660. The kernel supplies the caller's process, user and groups. A pidfd shows that the process number was not reused while the service read `/proc`.
- **Client.** `doas.xsh` and `unlock.xsh` run as the caller and are not trusted. The command, terminal type, streams, directory and terminal all come from the caller.
- **Root side.** `service.xsh`, `request.xsh`, `start.xsh`, the XSH runtime, xinit, `/etc/doas.conf`, `/etc/passwd`, `/etc/group` and `/etc/shadow`. Only root can write them.
- **Command.** It gets the caller's streams, directory and control group. It gets a new environment and a fixed `PATH`.
- **Programs of the same user are not separated from each other.** One of them can imitate a password prompt or control the terminal program. This was also true of `doas-rs`.

## Comparison with doas-rs (setuid)

| Subject | `doas-rs` at `cb97bed0` | Candidate |
| --- | --- | --- |
| Privilege | setuid program, started by the caller | root service; the client has no privileges |
| Limits the caller lives under | the kernel keeps them across the start | the service must check for them, and the check is incomplete (B2) |
| Policy files | `/etc/doas.conf`, then `/etc/doas.d/*.conf` | `/etc/doas.conf` only (B3) |
| Policy words | also `persist`, `keepenv`, `setenv` | any of them makes the whole file invalid (S5) |
| Who may ask | anyone the policy names | members of `wheel` only |
| Relative command with a slash | refused | accepted, from the caller's directory |
| Environment, limits, mask | from the caller, filtered | from the service |
| Terminal | the caller's own | a new one in the foreground, none in a pipeline, so `doas less` in a pipeline has no `/dev/tty` |
| Hangup signal | as the caller has it | always ignored (B1) |
| Needs a running service | no | yes, and a mounted cgroup v2 tree |

## Findings

A blocker must be fixed before approval. "Should fix" needs a fix or a recorded owner decision.

| ID | Severity | Place | Finding |
| --- | --- | --- | --- |
| B1 | blocker | `packages/laputa-doas/doas-service.xsh:3-10`, `request.xsh:122-134`, `docs/DOAS.md:53` | A restart of the service abandons running root commands |
| B2 | blocker | `packages/laputa-doas/request.xsh:39-47` | The check for confined callers is incomplete |
| B3 | blocker | `request.xsh:6,168`, `profiles/qemu-workstation/usr/lib/init/rc.d/01-workstation-lock.boot:2` | Rules in `/etc/doas.d`, `deny` included, are dropped in silence |
| S1 | should fix | `service.xsh:13-15,38`, `wire.xsh:37-55` | One program can keep the screen lock and `doas` from working |
| S2 | should fix | `installer/desktop_account.xsh:11`, `check-password.xsh:11` | The old password check stays free, so the new delay protects nothing |
| S3 | should fix | `request.xsh:145-156` | A failed unlock is not logged |
| S4 | should fix | `request.xsh:177-191` | A caller can push old entries out of the log |
| S5 | should fix | `policy.xsh:17,39-55` | An older valid policy can lock the administrator out after an update |
| S6 | should fix | `docs/DOAS.md:49` | The statement about the terminal is wrong |
| N1 | note | `request.xsh:130-133` | A command that ignores `TERM` outlives its client |
| N2 | note | `start.xsh:26-30`, `docs/DOAS.md` | There is no documented way to become root when the service cannot run |
| N3 | note | `start.xsh:12-16` | Relative commands follow a path text, not the directory that was lent |

### B1. A restart of the service abandons running root commands

xinit ends the whole control group of a service that stops or whose main process ends, because `stop_scope` defaults to `tree`. The processes that supervise commands are in that group. The commands are not: they are in the caller's group. The runtime also starts every command with the hangup signal ignored (`src/modules/unix.rs:1310` in XSH).

**Scenario.** An administrator runs a package update with `doas`. The update, or somebody else, restarts the `doas` service. The client prints "the service did not say how the command ended" and exits with 1. The update goes on as root without a terminal, and nothing can cancel it through `doas`. The administrator believes that it failed and starts it again.

**Evidence.** In a container, the reviewer sent the service and its worker `TERM` and then `KILL`, as xinit does. The client exited with 1. The root command went on under process 1 and wrote its file. The worker does not react to `TERM`, so the later `KILL` always hits it. `docs/DOAS.md:53` and the comment at the end of `service.xsh` promise the opposite for the client.

**Fix.** Set `stop_scope: "group"`, as `packages/oxish/service.xsh` does. Each worker already has its own session. Restore the default hangup action before the command starts. Add an installed test that stops and restarts the service, and kills its main process, while commands run with and without a terminal.

### B2. The check for confined callers is incomplete

`docs/DOAS.md` says that a confined program cannot become another user, as it could not with a setuid program. The check does not cover every form of confinement that the kernel would have kept across a setuid start. A caller under some of these forms gets a root command without them.

**Evidence.** The reviewer reproduced two forms in a container with a policy that permits the user. Both got a full root command. Details went to the maintainer privately. On an installed system with a password, the caller still needs the password or a rule that asks for none.

**Fix.** Refuse a caller if any part of its confinement state differs from what the service expects, and refuse when that state cannot be read. Write down the forms that cannot be detected. Add a refused case to the installed test for each form.

### B3. Rules in /etc/doas.d are dropped in silence

`doas-rs` reads `/etc/doas.d/*.conf` after the main file, and the last matching rule decides. The candidate never looks there. `/etc` stays when a system is updated.

**Scenario.** An administrator has `deny` rules in a file below `/etc/doas.d`. After the update they have no effect, and what they refused is permitted. Nothing is logged. The Workstation still writes a file there at each boot, with a comment that says that `doas` reads the directory. `docs/DOAS.md` does not mention the change; the description of #286 does.

**Evidence.** With `permit nopass :wheel` in the main file and `deny alice` in `/etc/doas.d/deny.conf`, `doas -n id` ran as root for `alice`.

**Fix.** Refuse to permit anything while `/etc/doas.d` holds a file other than the known lock rule, and say so in the log and to the caller. Or read the directory as before. Correct the comment and the documentation.

### S1. One program can keep the screen lock and doas from working

Unlock requests share the limits of commands: 32 for a user and 64 in all. A connection counts before it has sent anything. The time limit applies to each read, not to the whole message.

**Scenario.** A faulty or hostile program of the desktop user keeps 32 slow connections open. The lock then refuses the right password for as long as the program runs. Two members of `wheel` can do this to everybody, root included.

**Evidence.** A single slow request was still open after 32 seconds, against a limit of 5. With 32 of them, the unlock helper refused the right password. With 64 held, a request by root waited until some ended.

**Fix.** Give each message one deadline. Keep separate room for unlock requests and for root.

### S2. The old password check stays free

The installer still writes a rule that lets `wheel` run `check-password.xsh` as root without a password. The lock no longer uses it. That program answers at once, so the delay of 2 seconds in the service can be avoided.

**Evidence.** Eight workers made 3228 guesses in 15 seconds through the old check and 64 through the new one. `docs/TINYLAND.md` admits that tries are unlimited, and `doas-rs` had the same weakness, so this is not a regression.

**Fix.** Remove the rule from new installations and the program from the image once no older generation needs it.

### S3. A failed unlock is not logged

The unlock branch returns without a log line when the password is wrong. Guessing through it leaves no trace. Log the user and the process, never the password.

### S4. A caller can push old entries out of the log

The program name is logged in full, up to the request limit of 1 MiB, also for refused requests. xinit keeps the current file and three older ones of about 1 MiB each. A few refused requests can remove the record of earlier ones. The free password check also writes a line for each call.

**Evidence.** One refused request added 1,000,089 bytes. **Fix.** Log at most a few hundred bytes of the name.

### S5. An older valid policy can lock the administrator out

A policy with `persist`, `keepenv` or `setenv` was valid for `doas-rs`. Here it permits nothing, not even to root. Refusing is the safe choice, but the first sign is a failed `doas` after the update, when `doas` is what would repair it.

**Fix.** Check the policy before a generation with this package is activated, and document the return to the earlier generation.

### S6. The statement about the terminal is wrong

`docs/DOAS.md:49` says that the caller's other programs cannot read what the command asks for. The new terminal belongs to the caller, so they can. The reviewer read typed text from a second program of the same user. `doas-rs` had the same limit. Correct the sentence.

### Notes

- **N1.** The service sends `TERM` once and never `KILL`. A command that ignores it keeps running as root and keeps its slot. This follows the documentation, and killing root commands has its own risks. The owner should confirm it.
- **N2.** Root has no password, so `doas` is the only way to become root on the running system. The setuid program needed neither xinit nor cgroups. Document a tested recovery for a service that does not start.
- **N3.** `doas-rs` refused relative commands with a slash. A rule that names one should be refused here too.

## What holds

No defect was found in these points. The descriptor, environment, mask and service restart results come from experiments. The rest comes from reading the source:

- The peer's user and groups come from the kernel. Process number reuse is excluded by the pidfd check.
- Descriptors that arrive with a message are closed when the command starts. 100 extra ones sent with the password did not reach it, and 250 sent with a request were refused.
- The command gets a clean environment, mask 022, the target's groups, and none of the service's descriptors. Identity is set in the right order and errors stop the start.
- The connection and the log do not reach the command.
- The terminal name is checked before it is opened. Boot requires `dev.tty.legacy_tiocsti` to be 0.
- Locked, empty and missing password entries are refused for commands. The empty probe succeeds only for an account without a password.
- No arguments and no passwords are logged.
- The policy parser refuses a whole file with a line that it does not understand, and the last matching rule decides.
- A new service starts and answers while a command of the old one runs.

## Verified and relayed

**Verified by the reviewer:**

- The eight tests in `tests/system/doas.xsh` pass on the x86-64 host with the pinned XSH.
- The experiments above ran the unchanged candidate programs with the pinned XSH in containers without a network. xinit was not used: its behavior on a stop was read in `xinit/xinit.xsh` and imitated with signals. The containers had a temporary file system in place of a writable cgroup tree, so joining a real control group was not tested.

**Relayed from the implementer, not repeated:** hosted CI, `make census-workstation`, `workstation_installed.xsh`, `workstation_doas.xsh`, and `workstation_session.xsh` with its two failed clipboard checks (LAP-255). None of these tests covers B1, B2 or B3.

**Platform limits:** all evidence is from x86-64. There is none for aarch64, for Asterinas or for real hardware.

## What approval needs

1. Fixes for B1, B2 and B3, each with a regression test that fails on this candidate.
2. A fix or a recorded owner decision for S1 to S6.
3. The tests `tests/system/doas.xsh` and `workstation_doas.xsh` on the new candidate, with a service restart during a command and the refused confined callers in the installed test.
4. New artifact, generation and image digests, and an independent review of the changes.
