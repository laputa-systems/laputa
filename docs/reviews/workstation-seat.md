# Seat service review for gate U4

**Disposition: not approved for promotion of this candidate, for gate U4.** Two findings block it: a client that acknowledges a pause late can lose the seat for good, and the running service does not write its diagnostics and lacks adequate resource limits.

- Reviewer: independent agent review (Claude Opus), no part in the implementation.
- Date: 2026-12-30.
- Ticket: LAP-252. Requested by [#315](https://github.com/laputa-systems/laputa/issues/315) for [#286](https://github.com/laputa-systems/laputa/pull/286).

## What was reviewed

| Input | Identity |
| --- | --- |
| Candidate | `f3af429045f208a42486b2ddf004008f537632fd` |
| Merge base | `1f5de6e8870276e564dcde429a1523dfeaeba817` |
| XSH | `a8516f74b31f8fff0d319269da0f8411634a0184` |
| `laputa-seat-1-2` artifact key | `c5790b574ebce8747f8d087b14e290a0cb0b58c155154e4902cff1166ff0b789` |
| Image build (relayed) | `fdda1d3ec26345691221235aa1c2512aee4941c21a939fb7f8e91bd430bebb51` |
| Closure generation (relayed) | `e5edc095b572d38b7a63b0687ad5ee13f731e1ef1c6561837ee5d65d5fa62b4e` |
| Build plan (relayed) | `c836557d34a7bf398dd378980aec4dab7bbf32823dbcb5c6ca12e70e7d5c4865` |
| Incumbent source | Tinyland `5547e386da69cd678e6b172a0bdc0ff1ef4db70d`, `seatd` and `seatd-protocol` |

The scope was `packages/laputa-seat`, its service definition and profile wiring, its confinement entry, its tests and guest checks, and the XSH calls it uses. `laputa-doas` was not reviewed.

## Trust boundaries

- **Socket.** `/run/seatd.sock` has mode 0660, owner root and group `seat`. XSH creates it with mode 0600 before it can be connected to, and the service then opens it to the group, so there is no window in which others can connect. Group membership is the only authentication. The service reads the peer's process and user from the kernel, but only to log them.
- **Desktop user.** The desktop account is in `seat`, and its programs inherit the group. Any of them can wait for the seat and gets it when the compositor ends. The incumbent has the same boundary, and `docs/SEAT.md` states it.
- **Devices.** Only `/dev/dri/cardN` and `/dev/input/eventN` are accepted, written as the kernel writes them. The service opens the node without following a final link, then checks the type and major number of the open descriptor, so there is no race between check and use. The directories are writable only by root.
- **Privilege.** The service is an XSH interpreter that runs as root with no confinement. Its modules load from its own root-owned directory first, and the service definition passes only `PATH`.

## Comparison with seatd-rs

| Subject | seatd-rs | Candidate |
| --- | --- | --- |
| Messages, sizes, order of replies | seatd 0.9.3 | the same in every exchange compared |
| Late acknowledgement when nobody is active | the client gets the seat back | **the client stays paused (B1)** |
| Log | written as events happen | **held until the service exits (B2)** |
| Clients | no fixed limit | 16 (S1) |
| Failed revocation at a handoff | logged, and the handoff continues; an unacknowledged input device is waited for | the handoff waits until revocation succeeds, which is stricter and better |
| DRM master not available on open | logged, the device is lent anyway | refused, which is stricter |
| Device names | resolves links; any `/dev/dri/` node; `hidraw` | kernel names only; no render nodes or `hidraw` (N1) |
| Descriptors sent by a client | received and closed | refused by the kernel from Linux 6.16; an older kernel drops them |
| Service killed | devices stay with the old client until it ends | the same |

## Findings

### Blockers

**B1. A late acknowledgement can leave the client paused for good.** `packages/laputa-seat/seat.xsh:257-266`, with `:91` and `:458-462`.

After five seconds without an acknowledgement, the service clears the active client. If the seat comes round to the same client while it is still `Leaving`, `begin` does nothing. When the acknowledgement then arrives, `stopped` calls `pass_on` only if that client is still the active one, and it no longer is. The seat is free, the client is `Away`, and nothing enables it.

- *Without virtual consoles:* the compositor switches to a second client and stalls for more than five seconds. The second client ends. The compositor recovers and acknowledges, but never gets `ENABLE`.
- *With `seat-follows-consoles`:* the user switches away while the compositor is stalled, and returns after the limit. The late acknowledgement gives no `ENABLE`. The console stays in graphics mode with its keys off, and the client's request to switch consoles is refused with `EPERM`. The desktop cannot be used until the compositor or the service is restarted from elsewhere.

*Evidence:* both cases were reproduced, the second with the console and device fixtures of this repository. The incumbent, built from the pinned source, was given the first sequence and answered `ENABLE`. Its source handles the case on purpose in `seat_ack_disable_client` ("After the limit nobody may be active, and the seat may be this client's again"). `test_unacknowledged_disable_expires_and_late_ack_is_safe` acknowledges only while another client is active, so it misses this. `docs/SEAT.md` says that a late acknowledgement "is still accepted".

*Fix:* in `stopped`, call `pass_on` whenever no client is active after the acknowledgement. Add a test for each case.

**B2. The running service writes no diagnostics, and its resource limits are not adequate.** `print` and `eprint` in `packages/laputa-seat/seat.xsh`, for example `:79`, `:141`, `:157`, `:362`.

At the pinned XSH, output from `print` and `eprint` stays in the interpreter until the program ends or flushes it, and this service never flushes. A blocked handoff, a failed revocation or a refused client therefore does not appear in the log while it matters. After `SIGKILL` or a crash the messages are lost.

*Evidence:* with output to a file and to a pipe, nothing arrived while the service ran, and everything arrived at a normal stop. After `SIGKILL` the log was empty.

A member of `seat` can also make the service use resources without a bound. The details were reported privately.

*Fix:* write each line as it happens, and limit how often a client can cause one. Test that a line is readable while the service runs, and that memory stays bounded under a hostile client.

### Should fix

**S1. The client limit can keep a compositor out.** `packages/laputa-seat/seat.xsh:349-368`. Clients that hold a seat are never removed to make room, and the incumbent has no such limit. Programs of the desktop user can therefore stop a restarted compositor from connecting. The details were reported privately. *Fix:* limit clients per process, or keep room for a new client by removing the oldest one that waits.

**S2. One failed console query can block a console switch.** `packages/laputa-seat/seat.xsh:394`, `:465-466`. If `console.shown()` fails while the kernel waits for permission to switch, the error is dropped with no message. The signal has already been taken and `departing_console` is not set, so nothing retries, and the kernel keeps waiting. *Evidence:* with the console fixture, one failed query meant that the release was never sent in the three seconds observed, although later queries would have worked. *Fix:* record that a release is owed before the query, log the failure and retry.

### Notes

- **N1. Device names.** `packages/laputa-seat/device.xsh:15-28`. Links such as `/dev/dri/by-path/...`, render nodes and `hidraw` are refused. Tinyland does not need them. Another compositor might. `docs/SEAT.md` gives the rule but does not call it a difference from the incumbent.
- **N2. One slot for a console to give back.** `packages/laputa-seat/seat.xsh:168`. A second blocked departure overwrites the first, and that console is then not restored. This was found by reading and not reproduced. It needs two failed revocations.
- **N3. No console repair after a crash.** `packages/laputa-seat/seat.xsh:430-433`. A restarted service does not reset a console that its predecessor left in graphics mode with keys off. It recovers when a compositor takes the seat on that console. The incumbent has the same limit.
- **N4. No confinement.** `tests/system/maintained_services.xsh` lists the service as unconfined, as it did seatd. The service starts no program and needs no network, so no-new-privileges and a smaller set of capabilities should be possible.
- **N5. Kernel revocation has little test coverage.** The host tests use fixtures. The guest check covers a real handoff after a client closes its seat. It does not cover one after a switch request, or a real revocation failure.

## What held up

- The 19 tests in `tests/system/seat.xsh` pass on this host with the pinned XSH.
- After 1,500 connections with random or malformed input, the service still answered and had leaked no descriptor.
- XSH opens, accepts and passes descriptors with close-on-exec. Accepted sockets do not block, so a client that does not read cannot stall the service.
- A signal that arrives before the service waits still ends that wait, so console signals are not lost there.
- Revoked input devices stay revoked for every copy of the descriptor. The service treats only the expected kernel errors as already revoked.

## Verified and relayed

**Verified by the reviewer:** the source at the candidate and the XSH calls at the pin; the host tests; the experiments above, run without privileges on Linux 7.3.9; the comparison with a locally built incumbent; that the four installed files in the artifact match the candidate's source byte for byte; and that both hosted CI jobs passed.

**Relayed from the implementer, not repeated:** the image, generation and plan digests, for which no local copy was found; `make census-workstation`; `workstation_installed.xsh`; `workstation_doas.xsh`; and `workstation_session.xsh`, which passes its seat, lock, console switch and restart checks and fails two clipboard checks that LAP-255 tracks. No VM was started for this review, so DRM master, input revocation and real console switches were checked only by reading.

## Platform limits

The evidence is for x86-64 only, on KVM with virtual devices. There is none for aarch64, real graphics or input hardware, or Asterinas.

## What approval needs

1. B1 is fixed, with a regression test for each of the two cases that fails on this candidate.
2. B2 is fixed, with a test that reads the log of a running service and one that bounds memory under a hostile client.
3. S1 and S2 are fixed, or the owner accepts them in writing.
4. The installed Workstation checks run again on the new candidate, including a switch away and back in which the compositor acknowledges after more than five seconds.
5. An independent reviewer checks the fixes and records the new candidate, artifact and generation digests here.
