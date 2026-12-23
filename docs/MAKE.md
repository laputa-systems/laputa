# Make task graphs

Buildlib's `c_build.xsh` translates Makefile-style source lists, compiler flags, link
flags, and targets into explicit typed graphs. It does not parse GNU Makefiles,
implement implicit rules, or run recursive make. `ci/vm-module.lock` pins it,
`ci/xsh-release vmlib` installs it as `vmlib/c_build.xsh`, and recipes import it with
`use vmlib.c_build as make`. Change it in Buildlib, then move the pin.

The module exports `BUILD_EPOCH`, which Buildlib raises when a change can alter generated
commands or outputs. PM puts it in the artifact key of the packages that import the module;
see [PM](PM.md#identity-store-and-snapshots).

## Helpers

- `MakeTask` is the low-level graph unit; `plan_tasks` validates and returns
  the graph inventory in input order, and `run_tasks` schedules it.
- `compile_*_task` and `link_*_task` construct individual steps.
- `compile_c_tasks`, `compile_lo_tasks`, and `compile_cxx_tasks` map explicit
  source lists to stable object names and return `tasks`, `objects`, and `deps`.
- `task_deps` derives dependencies from selected task outputs.
- `c_program`, `c_shared_library`, `c_static_library`, and `c_multi_program`
  return inspectable `tasks`, `objects`, `deps`, and `output` data.
  `c_multi_program` supports grouped mixed C/C++ sources and chooses a C++ link
  step when a linked group needs it.
- `discover_sources`, `pkg_config_flags`, and `install_header_tree` handle
  source discovery, typed pkg-config flags, and header installation.
  `pkg_config_flags` takes the tool and its search paths from
  `pm_env.pkg_config_context()`.

`plan_tasks` checks graph structure and cycles without reading files or executing
tasks. Its inventory preserves dependency order and does not predict which tasks
are current or will run.

`MakeTask.argv` carries paths and strings as individual process arguments,
never shell source. `PkgConfigFlags` keeps compiler and linker flags as string
lists. The scheduler validates dependencies, compares input and output times at
nanosecond precision, honors depfiles and command stamps, rewrites native-cross
compiler commands, and runs independent tasks
in parallel. A task runs when any declared dependency ran in the same graph,
even if its output timestamps would otherwise appear current. A failed command
cancels unfinished peers. A task's stamp is removed before its command starts, and
stamps are published only after the entire graph succeeds, so a later run never
takes output from a failed or killed command for current.

Keep build decisions visible in recipes. Helpers should remove repeated object
naming and dependency bookkeeping while returning ordinary task data that a
recipe can inspect and compose. Buildlib's tests check the task contract, and
`tests/pm/pm_env.xsh` checks PM's pkg-config settings;
see [testing](TESTING.md) for running focused suites.
