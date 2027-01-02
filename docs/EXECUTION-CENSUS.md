# Execution census

`make census-workstation` boots the Workstation image in a guest and records
every program the system executes, from its first process on. It fails when a
program runs or stays resident that
[`programs.json`](../qualification/execution-census/programs.json) does not
list. Use it before and after you remove something from the system.

For [LAP-179](../work/tickets/LAP-179.json), exercise real usr and agent
workflows without each retired command's original binary. Compare the
[native closure](NATIVE-CENSUS.md#native-utility-displacement) before and
after. Require both an installed-file check and a runtime check. Reintroduce
an unused retired binary in a test generation and verify rejection even
without an execution event. Keep unknown executions and lost events fatal.

## Before a generation can run

PM checks the complete package root, any overlay changes and the output of
manual indexing before publication. Reuse checks the installed files again
and compares ownership with verified Store artifacts for the saved plan.
Hidden and ignored files, non-executable libraries and private bundles are
in scope. A failure to inspect a file or list its extended attributes fails
verification. The execution census still checks what actually ran.

Only the following package files may be setuid. When present they must be
native ELF, mode 4755, owned by the staging root's user, with the exact
package digest. Profiles need not include both.

| Package | Path |
| --- | --- |
| linux-pam | `/usr/bin/unix_chkpwd` |
| chromium | `/usr/lib/chromium/chrome_sandbox` |

PM rejects setgid files, other setuid files and any `security.capability`
attribute on regular files. Keep these exceptions narrow as privilege
separation replaces helpers. XSH must never run setuid.

The ELF check allows target musl and Crabc interpreters and rejects glibc
loaders, libc.so.6 and GLIBC version names in versioned dynamic string
tables. A musl loader alias alone cannot establish provenance. ELF with
neither an interpreter nor dependencies must match a reviewed producer,
target recipe fingerprint and installed path in
[`static_outputs`](../pm/root.xsh). Before changing an entry, verify the
producer's libc link inputs or pinned release provenance, then compare
`recipe_sha256` in the target build plan with the reviewed inputs. A change
of seed, recipe or payload encoding can require fresh review even when the
package version stays the same. These checks rely on the trusted build and
Store chain. ELF metadata cannot identify every statically linked object.

## Run it

```sh
make census-workstation
make census-workstation PREVIOUS=/path/to/report.json
make census-workstation CENSUS_PROFILE=qemu-workstation-station
```

The last one counts the [experimental native Wi-Fi station](TINYLAND.md#experimental-native-wi-fi-station),
and fails when a program or package of `wpa_supplicant` is left in that system.

The run writes three files to `target/laputa/qemu-workstation/census/`, or to the same place under
the profile you name:

- `report.json`: programs executed in each scenario with their count, what
  started them and the shortest lifetime; resident processes with threads, PSS
  and private memory; installed programs, scripts and libraries with owner and size.
- `closure.json` joins every installed row to the leased image's PM receipt.
  The guest must report the same receipt digest. The census validates the
  leased build plan and recomputes its runtime generation before writing
  `build_plan_sha256` and `recipe_sha256_by_artifact`. Look up a file's
  artifact key in that map for its exact PM recipe input digest. Build-only
  packages are excluded. `github_inputs_by_artifact` records GitHub release
  and source archive pins with full commit IDs and target checksums only
  when the local recipe reproduces that input digest. One package may use
  multiple repositories. A missing entry gives no revision evidence.
  `installed_sha256_by_path` records the bytes the guest read for each
  executable, library and script, including files with no known package.
  Links have no separate digest. The census rejects missing or extra hashes.
  These measurements alone establish neither origin nor execution.
  An unpackaged regular file is attributed to the Laputa repository when
  rebuilding the profile overlay reproduces the generation's overlay digest
  and the file at that path matches the guest hash. Its PM fields stay null.
  `proof_paths` lists scripts injected from the qualification disk. Retain
  them in the guest inventory but exclude them from shipped program counts.
  Their paths and bytes must match staging and cannot claim a PM or overlay file.
  The artifact key names the
  package build, not a source commit. The native census supplies package-level
  languages, repositories and intended replacements. A null value means
  unassigned or unknown. A traced exec with the same path and owner is
  `observed`. All other files are `installed`. Neither state proves
  qualification, library loading or an approved replacement.
- `summary.txt`: the same as text, without the file list.

The run prints when the guest reached each stage, in milliseconds after
power-on. At a load of about 10 on a 32-thread host, the kernel started the first
program after 18 seconds and the census ended after 159. If the first stage
takes much longer, repeat the census on a less busy host.

With `PREVIOUS`, compare the same architecture and profile. The run prints
changes and fails on each added native executable or library, including
a changed provider or file kind at an existing path. Removals cannot offset
additions. Copy the accepted report elsewhere before the next run replaces it.
Without a prior report the run still checks explicit retirements. After a
replacement qualifies, record the original executable and exclusive library
paths in the provider's optional `retired_native_paths` array under
`workstation` in [components.json](../qualification/native-census/components.json).
Use unique, normalized absolute paths. The closure check rejects an installed
native file at those paths even if it never runs or another package ships it.
An intended replacement alone leaves the paths unrestricted. A script or link
may reuse a command name, so check its targets and exercise it under the
execution census as well.

To see the census fail, add a program that no package owns and that ends at
once. The run must name `/usr/bin/census-probe`:

```sh
xsh qualification/execution-census/census.xsh -- --probe
```

## List a program

Each row of `programs.json` names a program, the package that owns it, why it
runs, and what should become of it. A program without a package comes from the
profile or from the image build; its package is `""`.

| Disposition | Meaning |
| --- | --- |
| `core` | The system does not work without it |
| `security-boundary` | It separates privileges or guards a secret |
| `on-demand` | A person or an application asked for it |
| `removal-candidate` | It should go or be replaced |

A row with the wrong package fails the census. A row whose program did not run
is only printed, because a scenario can miss it.

## Scenarios

Cold boot to the desktop, 30 seconds idle, locking, 30 seconds locked,
unlocking, a second terminal with two commands, Files via Super+E, opening
an image from a fixture folder in a separate viewer, cancelling a picker,
the volume keys, opening and closing the browser, and a virtual USB sound
card plugged in and pulled out. Memory and processes are counted at the
end of the idle and locked periods, after closing the file clients and
while the browser shows an empty page.

The census requires an execution of `view` in each file scenario and
`see` in the image scenario. Neither client may remain in these snapshots.
The picker runs standalone. Browser upload and save require separate checks.

usr's setup, a system upgrade, an agent's worktree and a self-hosted XSH build
are not covered.

## How it records

The kernel that Laputa ships has no tracing. The census boots
`linux-exec-trace`, the same kernel source and configuration plus the options
in [`exec-trace.fragment`](../packages/linux-exec-trace/files/exec-trace.fragment).
No profile installs it. Kernel memory and boot times from a census are
therefore not those of the shipped kernel.

- The kernel command line turns on the exec, fork and exit events before the
  first process starts, so a program that lives for microseconds is recorded.
- An exec of an XSH script names only `/usr/bin/xsh`. A probe at its first
  instruction records the script. The guest agent sets it up as PID 1, drops the
  proof disk setup from the report and then becomes `/init`. An agent thread marks
  the start of measurement once its probe is enabled. The reader checks
  the prelude against the proof disk shell and two XSH helper invocations.
  An unexpected program or missing start marker fails the run.
- The kernel counts events that it lost. The census fails if there is one, if
  the trace stops early, or if a script has no name.
- The agent and what it starts are left out.

## Native code

The report lists packages with ELF files that the component list of the
[native-code census](NATIVE-CENSUS.md) does not describe. What is linked into
them statically is unknown.
