# Laputa Agent Guide

Laputa is a Linux distribution built and managed in XSH. This monorepo owns
its package manager, recipes, init, installer, system tooling, and mirror.

**The [north star](https://github.com/laputa-systems/stuff/blob/main/docs/north-star.md):**
one typed XSH source tree builds, runs and repairs the system. XSH replaces glue, not products.

Read the [Laputa Charter](docs/charter.md) before design or priority decisions.

For fleet-owned work, read the [Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md):
**Own the stack. Kill needless machinery. Prove it where it runs.**


The [roadmap](docs/roadmap.md) holds all current and future work; its Status is
the resume point. Read it before planning feature or architecture work.
[work/tickets](work/tickets) owns bounded
follow-ups. Roadmap items are not blanket implementation authority. Do not
install on real hardware before the Workstation install gate in the roadmap passes;
preparing drivers, firmware and VM stand-ins is in scope.

## Commands

The root `Makefile` is the entry point; `ARCH` defaults to the host.

- Bootstrap: `make host-xsh` (Linux; it also installs Buildlib's QEMU supervision and C build modules into `vmlib/`), `make fetch`, `make seed`.
- Packages: `make plan`, `make build [PKGS=… | STOP=pre-linux]`.
- Mirror and roots: `make mirror`, `make publish`, `make root PKGS="…"`.
- Check: `make check`; focused tests: `$XSHT test tests/pm/pm_plan.xsh`.
- Suites: `make test-pm`, `make test-system`, `make test-xinit`, `make test-linux`, `make test-xinfra`, `make test-bench`.
- Mirror checks: `make mirror-build`, `make mirror-test`.

Host-tool setup, the full target reference, and cleanup are in
[development](docs/DEVELOPMENT.md).

## Hard invariants

- Read `../xsh/AGENTS.md` before editing XSH or writing `.xsh` here.
- Use typed imports, structured argv, explicit effects, and `?` at error boundaries.
- Public exports need domain-qualified names where the global symbol table could collide.
- `pm/recipe.xsh` is the sole dynamic recipe boundary; preserve PM module ownership.
- Package builds must not rely on `/bin/sh`, `/usr/bin/sh`, or `SHELL`, including generated rules.
- Kernel userspace consumers build-depend on `linux-headers`, never `linux`.
- Document regeneration beside generated package inputs; expose XSH applets only as needed.
- Use the typed profile CLI; stage container builds locally and publish complete outputs atomically.
- `system/qemu.xsh` owns host QEMU mechanics; profiles hold system intent.
- Linux x86_64/aarch64 is Tier 1, Asterinas a strategic Tier 1 target and macOS arm64 a Tier 2 build host that never constrains the Linux workflow; see [platforms](docs/CORE-INFRASTRUCTURE.md#platforms).
- Fix required Asterinas syscalls in the pinned fork with kernel tests, without userspace workarounds or skips.
- xinit must own process groups, use auditable signals, and avoid order-dependent global state.
- xinit test-only switches must not change production behavior.
- Service schema changes update every installed/generated service and run `xsh xinit/xinit.xsh -- check PATH`.

## Topic owners

| Topic | Documentation |
|---|---|
| Host setup, bootstrap, make targets, derived state | [Development](docs/DEVELOPMENT.md) |
| Layout, ownership, identities, image boundaries | [Core infrastructure](docs/CORE-INFRASTRUCTURE.md) |
| Recipes, source inputs, plans, store, roots, publication | [Package manager](docs/PM.md) |
| Typed Makefile-style build graphs | [Make task graphs](docs/MAKE.md) |
| Meson and Ninja build commands (vendored gluon, Laputa harness) | [Development](docs/DEVELOPMENT.md#meson-and-ninja-build-commands) |
| Vision, scope, priorities, acceptance milestones | [Roadmap](docs/roadmap.md) |
| Open work | [Laputa TODO](work/tickets), [joint-review TODOs in XSH](https://github.com/laputa-systems/xsh/tree/master/work/tickets) |
| Focused tests and wider verification | [Testing](docs/TESTING.md) |
| Native Docker/QEMU profile and graphical proof | [QEMU](docs/QEMU.md) |
| Guest compiler and self-hosting proof | [Self-hosting](docs/SELF-HOSTING.md) |
| Static and shared native code in the graphical profile and Play | [Native census](docs/NATIVE-CENSUS.md) |
| What the Workstation executes, keeps resident and installs | [Execution census](docs/EXECUTION-CENSUS.md) |
| Shared font libraries, discovery, shaping, and guest proof | [Font stack](docs/FONT-STACK.md) |
| Remote administration over XSH's native SSH client | [Remote administration](docs/REMOTE-ADMIN.md) |
| xnet encrypted mesh node package, xinit service and firewall rules | [xnet](docs/XNET.md) |
| Tinyland kiosk and Workstation desktop profiles, evidence, and remaining roadmap | [Tinyland](docs/TINYLAND.md) |
| Desktop sound: mixing, volume, card routing and its drill | [Audio](docs/AUDIO.md) |
| Who may use the screen and the input devices, and virtual consoles | [Seat service](docs/SEAT.md) |
| Becoming root: `doas`, its service and policy | [Becoming root](docs/DOAS.md) |
| Installer images, install policy, QEMU harness | [Installer](docs/INSTALLER.md) |
| Pinned Asterinas/Firecracker build, test, serial shell | [Asterinas](docs/ASTERINAS.md) |
| Root bundle, trust policy, signed releases | [Certificate trust](docs/CERTIFICATE-TRUST.md) |
| Credential file ownership and modes | [Security](docs/SECURITY.md) |
| Persistent jobs, retries, cancellation, and scheduler recovery | [Timers](docs/TIMERS.md) |
| Backup quiescence, retention, keys, and restore binding | [Backups](docs/BACKUP.md) |
| Mirror host/Cloudflare operations and rollback | [Mirror deployment](docs/MIRROR-DEPLOYMENT.md) |
| Mirror invocation, publishing, client settings | [Mirror usage](mirror/README.md) |
| xinfra Alpine host configuration management (imported from laputa-systems/xsh-infra at e293bfd) | [xinfra](xinfra/AGENTS.md) |
| ntpd-rs clock service (Graviola profile, in-tree) | [ntpd-rs](ntpd-rs/AGENTS.md) |
| xinit command line | [xinit](xinit/README.md) |
| Power-on to desktop, step by step | [Boot chain](docs/BOOT.md) |
| PID 1, inittab, service fields and commands | [xinit contract](xinit/docs/INIT.md) |
| Scanner, readiness, status, control plane | [xinit supervision](xinit/docs/SUPERVISION.md) |
| WebAuthn API used by the mirror | [WebAuthn](mirror/webauthn-minimal/README.md) |
| Mesa generator replacement and regeneration | [Mesa generated inputs](packages/mesa/files/generated/README.md) |

Read both xinit docs before changing its inittab engine, scanner, readiness,
or status handling. Fixtures under `tests/*/fixtures/` are inputs, not tests.

## Shared native components

Tinyland and seatd-protocol are maintained in the independent
`laputa-systems/tinyland` workspace. Recipes consume checksum-pinned upstream commits and lockfiles.
Submit shared fixes, adjustments, and features upstream first, verify them
there, then update recipe pins and qualify the installed artifacts here.
Do not vendor these implementations or retain consumer-only patches.
Component Cargo suites belong upstream; package and guest integration tests
belong in this repository.

The SSH server, session helper, client and key generator are built in
`laputa-systems/ssh-build`. `packages/upstream_pins.xsh` holds the one release pin: the
`oxish` package installs the server and its xinit service modules, and `oxish-client`
installs the client as `/usr/bin/ssh`. Do not add an SSH implementation here.
