##! What each kernel build task may reach when it runs confined to its declared paths.
use vmlib.c_build as make

# Headers that sources include by a path outside their include path, by the directory of the source.
const private_headers: Map[List[Str]] = {
  "arch/x86/boot/compressed": ["arch/x86/entry/calling.h", "arch/x86/kernel/verify_cpu.S", "arch/x86/mm/ident_map.c", "lib/cmdline.c", "lib/ctype.c", "lib/decompress_inflate.c", "lib/zlib_inflate"],
  "arch/x86/events/amd": ["arch/x86/events/perf_event.h", "arch/x86/events/perf_event_flags.h"],
  "arch/x86/events/intel": ["arch/x86/events/perf_event.h", "arch/x86/events/perf_event_flags.h", "arch/x86/events/probe.h"],
  "arch/x86/events/zhaoxin": ["arch/x86/events/perf_event.h", "arch/x86/events/perf_event_flags.h"],
  "arch/x86/kernel": ["arch/x86/entry/calling.h", "arch/x86/xen/xen-head.S", "scripts/dtc/libfdt"],
  "arch/x86/kernel/acpi": ["arch/x86/realmode/rm/wakeup.h"],
  "arch/x86/mm/pat": ["arch/x86/mm/mm_internal.h"],
  block: ["fs/internal.h"],
  "block/partitions": ["block/blk-crypto-internal.h", "block/blk.h"],
  "drivers/acpi/x86": ["drivers/acpi/internal.h", "drivers/acpi/sleep.h"],
  "drivers/ata": ["drivers/scsi/scsi_transport_api.h"],
  "drivers/base/firmware_loader": ["drivers/base/base.h"],
  "drivers/base/firmware_loader/builtin": ["drivers/base/firmware_loader/firmware.h"],
  "drivers/base/power": ["drivers/base/base.h"],
  "drivers/char": ["drivers/tty/hvc/hvc_console.h"],
  "drivers/cpufreq": ["drivers/thermal/intel/thermal_interrupt.h"],
  "drivers/gpu/drm/i915/gt": ["drivers/platform/x86/intel_ips.h"],
  "drivers/hid/i2c-hid": ["drivers/hid/hid-ids.h"],
  "drivers/iommu/amd": ["drivers/iommu/iommu-pages.h", "drivers/iommu/irq_remapping.h"],
  "drivers/iommu/generic_pt/fmt": ["drivers/iommu/generic_pt", "drivers/iommu/iommu-pages.h"],
  "drivers/iommu/intel": ["drivers/iommu/dma-iommu.h", "drivers/iommu/iommu-pages.h", "drivers/iommu/irq_remapping.h"],
  "drivers/iommu/iommufd": ["drivers/iommu/iommu-priv.h"],
  "drivers/nvmem/layouts": ["drivers/nvmem/internals.h"],
  "drivers/of": ["scripts/dtc/libfdt"],
  "drivers/pci/controller": ["drivers/pci/pci.h"],
  "drivers/pci/hotplug": ["drivers/pci/pci.h", "drivers/pci/pcie/portdrv.h"],
  "drivers/pci/msi": ["drivers/pci/pci.h"],
  "drivers/pci/pcie": ["drivers/pci/pci.h"],
  "drivers/pnp/pnpacpi": ["drivers/pnp/base.h"],
  "drivers/tty/serial/8250": ["drivers/tty/serial/serial_mctrl_gpio.h"],
  "drivers/usb/storage": ["drivers/scsi/sd.h"],
  fs: ["mm/internal.h", "mm/vma.h"],
  "fs/efivarfs": ["fs/internal.h"],
  "fs/iomap": ["fs/internal.h"],
  "fs/notify": ["fs/internal.h", "fs/mount.h"],
  "fs/notify/inotify": ["fs/notify/fdinfo.h"],
  "fs/proc": ["fs/mount.h", "lib/kstrtox.h"],
  kernel: ["lib/kstrtox.h", "mm/internal.h", "mm/vma.h"],
  "kernel/futex": ["kernel/locking/rtmutex_common.h"],
  "kernel/rcu": ["kernel/locking/rtmutex_common.h", "kernel/time/tick-internal.h", "kernel/time/tick-sched.h", "kernel/time/timekeeping.h"],
  "kernel/sched": ["io_uring/io-wq.h", "kernel/locking/mutex.h", "kernel/smpboot.h", "kernel/workqueue_internal.h"],
  "kernel/trace": ["block/blk-crypto-internal.h", "block/blk.h"],
  lib: ["mm/internal.h", "mm/vma.h"],
  "lib/zstd/compress": ["lib/zstd/common"],
  "lib/zstd/decompress": ["lib/zstd/common"],
  mm: ["kernel/rcu/rcu.h"],
  "net/bridge/netfilter": ["net/bridge/br_private.h"],
  "net/core": ["net/bridge/br_private.h"],
  "net/ethtool": ["net/core/dev.h"],
  "net/ipv4": ["net/core/devmem.h"],
  "net/ipv4/netfilter": ["net/netfilter/xt_repldata.h"],
  "net/ipv6": ["net/bridge/br_private.h"],
  "net/ipv6/netfilter": ["net/netfilter/xt_repldata.h"],
}

pure include_paths(argv: List[Str]) -> List[Path] {
  collect {
    for index, word in argv {
      if word in ["-I", "-include"] and index + 1 < argv.len() {
        yield fp"{argv[index + 1]}"
      } else if word.starts_with("-I") and word != "-I" {
        yield fp"{word.byte_slice(2)}"
      }
    }
  }
}

# Landlock allows whole directories, and a task that writes to the top of the source tree would get all of it.
pure writes_to_source_root(task: make.MakeTask) -> Bool {
  true in [output.parent == "" or output.parent == "." for output in task.outputs]
}

proc task_access(task: make.MakeTask, root: Str, tools: List[Path]) -> Result[make.TaskAccess] {
  let argv = make.argv_text(task.argv)?
  if task.depfile == "" {
    let links = [entry for entry in [fp"{root}/usr/include", fp"{root}/usr/lib"] if argv[0] == f"{root}/usr/bin/cc"]
    # A thin archive names the objects of the archives it holds, and `llvm-ar` opens them.
    let members = [p".xsh-kbuild" for input in task.inputs if input.ext == "a"]
    return {read: [@tools, @links, @members], write: []}
  }
  let source = task.inputs[0]
  let directory = source.parent
  let headers = [fp"{header}" for header in private_headers.get(directory.display()) ?? []]
  let included = [entry for entry in include_paths(argv) if entry.exists()?]
  return {read: [@tools, @included, @headers], write: []} when source.ext != "S"

  # An assembly source can embed any file, and no depfile records that. So only the text beside it is allowed.
  let beside = [entry.path for entry in fs.children(directory)? if entry.path.ext in ["h", "S"]]
  let elsewhere = [entry for entry in included if entry.normalize() != directory]
  {read: [@tools, @beside, @elsewhere, @headers], write: []}
}

# The compiler preprocesses an assembly source into a temporary file. The usual directory for those can hold the whole source tree, so the file goes beside the output. A compile sets no other environment.
pure with_own_scratch(task: make.MakeTask) -> make.MakeTask {
  return task unless task.depfile != "" and task.inputs[0].ext == "S"
  {...task, env: {TMPDIR: task.outputs[0].parent.display()}}
}

## Whether kernel build tasks run confined. `choice` is `XSH_LINUX_KBUILD_CONFINE`: 1 confines, 0 does not, and without it the package manager's x86_64 builds do. `private_headers` covers no other architecture.
export pure wanted(choice: Str, build_root: Str, arch: Str) -> Result[Bool, Error] {
  fail f"XSH_LINUX_KBUILD_CONFINE is 0 or 1, not {choice}" unless choice in ["", "0", "1"]
  return build_root != "" and arch == "x86_64" when choice == ""
  choice == "1"
}

# Every task would fail on such a host, each with its own message.
proc require_kernel_support(tool: Path) {
  let nowhere: List[Path] = []
  match linux.run_confined(process.command_argv(tool, [tool.display(), "--version"]), read: [p"/"], write: nowhere) {
    Ok(_) => {}
    Err(problem) => fail f"confined kernel tasks need a Linux kernel with Landlock ABI 6 (6.12 or later): {problem.message}. Set XSH_LINUX_KBUILD_CONFINE=0 to build without confinement"
  }
}

proc confinement(tasks: List[make.MakeTask]) -> Result[make.Confinement?] {
  let root = e"XSH_PM_BUILD_ROOT" ?? ""
  return null unless wanted(e"XSH_LINUX_KBUILD_CONFINE" ?? "", root, e"XSH_PM_TARGET_ARCH" ?? "")?
  fail "confined kernel tasks need XSH_PM_BUILD_ROOT" when root == ""
  require_kernel_support(fp"{root}/usr/bin/xsh")
  let runners = [fp"{entry}/vmlib/confined_task.xsh" for entry in (e"XSH_MODULE_PATH" ?? "").split(":") if fp"{entry}/vmlib/confined_task.xsh".exists()?]
  fail "confined kernel tasks need vmlib/confined_task.xsh on XSH_MODULE_PATH" when runners.is_empty()
  let tools = [tool for tool in [fp"{root}/usr/bin/xsh", fp"{root}/usr/bin", p"/bin/xsh", p"/usr/lib/llvm23", p"/lib"] if tool.exists()?]
  let confined = [task for task in tasks if ! writes_to_source_root(task)]
  print f"xsh-kbuild-confined {confined.len()} of {tasks.len()} tasks"
  make.Confinement(
    xsh: fp"{root}/usr/bin/xsh",
    runner: runners[0],
    tasks: {[task.name]: task_access(task, root, tools)? for task in confined},
  )
}

## Run kernel build tasks. When `wanted` says so, every task that writes below the top of the source tree runs confined: a compile reads its inputs, its include path and the listed private headers, but from the directory of an assembly source only headers and assembly. Any other task reads its inputs, and an archive of archives also the objects they name.
export proc run_tasks(tasks: List[make.MakeTask], jobs_count: Int) [fs, process, env, error] -> Result[Unit, Error] {
  let access = confinement(tasks)?
  make.run_tasks(if access == null { tasks } else { [with_own_scratch(task) for task in tasks] }, jobs_count, confinement: access)
}
