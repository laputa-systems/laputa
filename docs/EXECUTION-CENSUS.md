# Execution census

`make census-workstation` boots the Workstation image in a guest and records
every program the system executes, from its first process on. It fails when a
program runs or stays resident that
[`programs.json`](../qualification/execution-census/programs.json) does not
list. Use it before and after you remove something from the system.

## Run it

```sh
make census-workstation
make census-workstation PREVIOUS=/path/to/report.json
```

The run writes two files to `target/laputa/qemu-workstation/census/`:

- `report.json`: programs executed in each scenario with their count, what
  started them and the shortest lifetime; resident processes with threads, PSS
  and private memory; installed programs, scripts and libraries with owner and size.
- `summary.txt`: the same as text, without the file list.

The run prints when the guest reached each stage, in milliseconds after
power-on. At a load of about 10 on a 32-thread host, the kernel started the first
program after 18 seconds and the census ended after 159. If the first stage
takes much longer, repeat the census on a less busy host.

With `PREVIOUS`, the run also prints what changed since that report. Copy a
report elsewhere before the next run, which replaces it.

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
unlocking, a second terminal with two commands, the volume keys, opening and
closing the browser, and a virtual USB sound card plugged in and pulled out.
Memory and processes are counted at the end of the idle and locked periods and
while the browser shows an empty page.

usr's setup, a system upgrade, an agent's worktree and a self-hosted XSH build
are not covered.

## How it records

The kernel that Laputa ships has no tracing. The census boots
`linux-exec-trace`, the same kernel source and configuration plus the options
in [`exec-trace.fragment`](../packages/linux-exec-trace/files/exec-trace.fragment).
No profile installs it. Kernel memory and boot times from a census are
therefore not those of the shipped kernel.

- The guest agent runs as PID 1 after the test disk has supplied the probes.
  It arms the XSH entry probe first, since an exec can name only the
  interpreter. It then enables fork, exit and exec events before starting
  any workload, including the optional unknown-program probe.
- The trace must show PID 1 starting `/init`. This covers even short-lived
  boot programs without counting the harness that installed the agent.
- The kernel counts events that it lost. The census fails if there is one, if
  the trace stops early, or if a script has no name.
- The agent and what it starts are left out.

## Native code

The report lists packages with ELF files that the component list of the
[native-code census](NATIVE-CENSUS.md) does not describe. What is linked into
them statically is unknown.
