# Laputa

Laputa is a small Linux distribution for aarch64 and x86_64, using musl and
XSH for its package manager, recipes, init system, installer, and system tools.

The goal is a system that one typed XSH source tree builds, configures, runs, updates and
repairs, and that can build its own successor and safely switch to it. Read
[the north star](https://github.com/laputa-systems/stuff/blob/main/docs/north-star.md).

## Get and run it

The current installer workflow uses locally built packages and runs in QEMU.
Prepare the checkout's local packages with the
[bootstrap instructions](docs/DEVELOPMENT.md#local-bootstrap). Then, on aarch64
with the local mirror running, run:

```sh
make installer-qemu-manual
```

Inside the guest, run `setup-laputa` to choose an installation disk, or
`setup-laputa --ci` for the harness's small test disk. Installation repartitions
the selected disk. The installed user is `laputa`. A desktop install asks for that
user's password, and `doas` then requires it; without one, wheel members use
`doas` without a password.

The manual harness writes its ISO, matching kernel, and target disk under
`target/laputa-installer/`. Image creation and the automated installation
proof (`make installer-qemu-test`) support both architectures and write under
`target/laputa-installer-<arch>/` and `target/laputa-installer-<arch>-qemu/`.
The harness boots the kernel directly; standalone firmware boot of the ISO is
not supported. See the [installer guide](docs/INSTALLER.md) for host requirements and boot
limitations.

For the canonical Tinyland kiosk with Ghostty, on a host with a virgl-capable
QEMU and GPU render node, after preparing the seed run:

```sh
make profile-boot
```

This builds and boots the `qemu-tinyland-ghostty` profile for the host
architecture. It uses KVM on Linux or HVF on Apple Silicon macOS and stores the
system under `target/laputa/qemu-tinyland-ghostty/`. The
[QEMU guide](docs/QEMU.md) covers requirements and outputs. A
headless Asterinas/Firecracker guest is also available on x86_64 Linux; see
[Asterinas](docs/ASTERINAS.md).

## Packages and services

`pm` works with explicit plans and immutable runtime generations. It has no
default remote repository. Set `XSH_PM_REPO` to a mirror URL to plan against
its package index; leave it empty for offline planning. Publishing to an
authenticated mirror also needs `LAPUTA_TOKEN`. Run `pm --help` for commands;
the [PM contract](docs/PM.md#commands) covers their behavior.

`xinit` manages services, for example:

```sh
xinit list
xinit status SERVICE
xinit start SERVICE
xinit stop SERVICE
```

The [xinit guide](xinit/docs/INIT.md) covers service configuration and output, and the
[boot chain](docs/BOOT.md) follows a machine from power-on to its desktop.
The [certificate-trust guide](docs/CERTIFICATE-TRUST.md) records root updates and TLS consumer coverage.
The [mirror guide](mirror/README.md) covers running a package mirror.

`capsh -- SCRIPT ARGS...` runs an XSH script. Use
`capsh --shell=/path/to/program -- ARGS...` to launch another executable.

## Help and licensing

Run `pm --help` or see the linked guides. When reporting a problem, include
the command, host architecture, and relevant output.

Original Laputa code is licensed under [Apache-2.0](LICENSE), subject to the
[licensing scope and deployment notice](LICENSING.md). Package recipes declare
upstream licenses individually; packaged components retain their own terms.
