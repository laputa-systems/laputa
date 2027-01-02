use packages.linux.PKGBUILD-shared as linux_shared
use packages.linux.confine
use packages.linux.kbuild
use vmlib.c_build as make

type ArchiveTaskReport = {argv: List[Str], outputs: List[Str]}

type ArchivePlanReport = {task_count: Int, tasks: List[ArchiveTaskReport]}

type ArchiveSummaryReport = {
  format: Str, archives: List[Str], link_inputs: List[Str], generated_objects: List[Str],
  missing_sources: List[Str], duplicate_outputs: List[Str], task_count: Int,
}

type ArchiveCompileTaskReport = {source: Str, flags: List[Str]}

type ArchiveAnalysisResult = {object: Str, tasks: List[ArchiveCompileTaskReport]}

proc write_fixture(root: Path) {
  fp"{root}/init/lib".mkdir()
  fp"{root}/block".mkdir()
  fp"{root}/net".mkdir()
  fp"{root}/fs".mkdir()
  fp"{root}/fs/proc".mkdir()
  fp"{root}/fs/devpts".mkdir()
  fp"{root}/fs/ramfs".mkdir()
  fp"{root}/mm".mkdir()
  fp"{root}/arch/arm64/kernel".mkdir()

  fp"{root}/.config".write(
    """CONFIG_BLOCK=y
CONFIG_NET=y
CONFIG_INET=y
CONFIG_HYPERV=m
CONFIG_MMU=y
CONFIG_UNIX98_PTYS=y
# CONFIG_UNUSED is not set
""",
  )

  fp"{root}/Kbuild".write(
    """core-y += arch/$(SRCARCH)/kernel/
obj-y += init/
obj-y += fs/ mm/
obj-y += core.o $(core-y)
helper_files = libhelper.o
lib-y += $(helper_files)
combo-y += combo-a.o combo-b.o
obj-y += combo.o
obj-$(CONFIG_BLOCK) += block/
obj-$(CONFIG_NET) += net/
obj-$(CONFIG_UNUSED) += unused/
obj-$(subst m,y,$(CONFIG_HYPERV)) += hyperv.o
ifeq ($(CONFIG_BLOCK),y)
obj-y += conditional.o
endif
ifeq ($(CONFIG_UNUSED),y)
obj-y += skipped.o
endif
""",
  )

  fp"{root}/Makefile".write(
    """obj-y += wrong-precedence.o
""",
  )

  fp"{root}/init/Kbuild".write(
    """obj-y += main.o \\
  lib/
""",
  )

  fp"{root}/init/lib/Makefile".write(
    """obj-y += helper.o
""",
  )

  fp"{root}/block/Kbuild".write(
    """obj-y := blk-core.o
""",
  )

  fp"{root}/net/Kbuild".write(
    """obj-$(CONFIG_INET) += ipv4.o
""",
  )

  fp"{root}/fs/Kbuild".write(
    """obj-y += proc/ devpts/ ramfs/
""",
  )

  fp"{root}/fs/devpts/Kbuild".write(
    """obj-$(CONFIG_UNIX98_PTYS) += devpts.o
devpts-$(CONFIG_UNIX98_PTYS) := inode.o
""",
  )

  fp"{root}/fs/proc/Makefile".write(
    """obj-y += proc.o
proc-y := nommu.o task_nommu.o
proc-$(CONFIG_MMU) := task_mmu.o
proc-y += inode.o
""",
  )

  fp"{root}/fs/ramfs/Kbuild".write(
    """obj-y += ramfs.o
file-mmu-y := file-nommu.o
file-mmu-$(CONFIG_MMU) := file-mmu.o
ramfs-objs += inode.o $(file-mmu-y)
""",
  )

  fp"{root}/mm/Kbuild".write(
    """obj-y += mm.o
mmu-y := nommu.o
mmu-$(CONFIG_MMU) := highmem.o memory.o
""",
  )

  fp"{root}/arch/arm64/kernel/Kbuild".write(
    """obj-y += head.o
""",
  )
}

pure contains_path(paths: List[Path], target: Str) -> Bool {
  for path_value in paths {
    return true when path_value.display() == target
  }

  false
}

proc test_builtin_archive_plan(
  cache: Path,
  plan: kbuild.KbuildPlan,
  cc: Path,
  triple: Str,
  cflags: List[Str],
  defs: List[Str],
  includes: List[Str],
) -> Result[kbuild.BuiltinArchivePlan] {
  env ({XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_COMPILE_FLAGS_CACHE_DIR: cache.display(),
    XSH_LINUX_KBUILD_TRUST_COMPILE_FLAGS_CACHE: "0"}) {
    return kbuild.plan_builtin_archives(plan, cc, triple, cflags, defs, includes)?
  }
}

proc test_builtin_archive_plan_with_workers(
  cache: Path,
  plan: kbuild.KbuildPlan,
  cc: Path,
  triple: Str,
  cflags: List[Str],
  defs: List[Str],
  includes: List[Str],
  analysis_jobs: Int,
  xsh_bin: Path,
  worker: Path,
) -> Result[kbuild.BuiltinArchivePlan] {
  env ({XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_COMPILE_FLAGS_CACHE_DIR: cache.display(),
    XSH_LINUX_KBUILD_TRUST_COMPILE_FLAGS_CACHE: "0"}) {
    return kbuild.plan_builtin_archives_with_analysis_workers(
      kbuild.prepare_archive_analysis(plan, triple)?,
      cc,
      cflags,
      defs,
      includes,
      analysis_jobs,
      xsh_bin,
      worker,
    )?
  }
}

pure composite_has_member(plan: kbuild.KbuildPlan, object: Str, member: Str) -> Bool {
  for composite in plan.composites {
    if composite.object.display() == object {
      return contains_path(composite.members, member)
    }
  }

  false
}

test test_kbuild_discovers_configured_obj_y_dirs_and_objects [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild")?
  write_fixture(root)
  let config = kbuild.load_config(fp"{root}/.config")?
  let plan = kbuild.discover_plan(root, config, "arm64")?
  assert contains_path(plan.dirs, ".")
  assert contains_path(plan.dirs, "init")
  assert contains_path(plan.dirs, "init/lib")
  assert contains_path(plan.dirs, "block")
  assert contains_path(plan.dirs, "net")
  assert contains_path(plan.dirs, "arch/arm64/kernel")
  assert contains_path(plan.dirs, "unused") == false
  assert contains_path(plan.objects, "core.o")
  assert contains_path(plan.objects, "wrong-precedence.o") == false
  assert contains_path(plan.lib_objects, "libhelper.o")
  assert contains_path(plan.objects, "combo.o")
  assert plan.composites.len() == 4
  assert plan.composites[0].object == "combo.o"
  assert contains_path(plan.composites[0].members, "combo-a.o")
  assert contains_path(plan.composites[0].members, "combo-b.o")
  assert contains_path(plan.objects, "hyperv.o")
  assert contains_path(plan.objects, "conditional.o")
  assert contains_path(plan.objects, "skipped.o") == false
  assert contains_path(plan.objects, "init/main.o")
  assert contains_path(plan.objects, "init/lib/helper.o")
  assert contains_path(plan.objects, "block/blk-core.o")
  assert contains_path(plan.objects, "net/ipv4.o")
  assert contains_path(plan.objects, "arch/arm64/kernel/head.o")
  assert contains_path(plan.objects, "fs/proc/proc.o")
  assert contains_path(plan.objects, "fs/ramfs/ramfs.o")
  assert contains_path(plan.objects, "mm/mm.o")
  assert contains_path(plan.objects, "fs/proc/nommu.o") == false
  assert contains_path(plan.objects, "fs/proc/task_nommu.o") == false
  assert contains_path(plan.objects, "fs/ramfs/file-nommu.o") == false
  assert contains_path(plan.objects, "mm/nommu.o") == false
  assert composite_has_member(plan, "fs/proc/proc.o", "fs/proc/task_mmu.o")
  assert composite_has_member(plan, "fs/ramfs/ramfs.o", "fs/ramfs/file-mmu.o")
  assert composite_has_member(plan, "fs/devpts/devpts.o", "fs/devpts/inode.o")
  assert plan.unsupported.is_empty()
}

test test_kbuild_worker_records_bind_included_inputs [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-worker-inputs")?
  fp"{root}/.config".write("")
  fp"{root}/Kbuild".write("include $(src)/objects.include\n")
  let included = fp"{root}/objects.include"
  included.write("obj-y := before.o\n")
  let config = kbuild.load_config(fp"{root}/.config")?
  let before = kbuild.scan_record_for_dir(root, config, "x86", p".")?
  included.write("obj-y := after.o\n")
  let after = kbuild.scan_record_for_dir(root, config, "x86", p".")?
  assert before.plan.objects == ["before.o"]
  assert after.plan.objects == ["after.o"]
  assert before.file_hash != ""
  assert before.file_hash != after.file_hash
}

test test_kbuild_local_record_graph_matches_default [fs, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-local-records")?
  let default_out = test.temp_path(ctx, name: "linux-kbuild-default-plan")
  let local_out = test.temp_path(ctx, name: "linux-kbuild-local-plan")
  write_fixture(root)
  let config = kbuild.load_config(fp"{root}/.config")?
  let default_plan = kbuild.discover_plan(root, config, "arm64")?
  let observed = kbuild.discover_with_inputs(
    root,
    config,
    "arm64",
    {
      progress: false,
      progress_every: 100,
      jobs: 1,
      local_records: true,
      local_record_cache: false,
      build_plan: true,
    },
  )?
  let local_plan = observed.plan
  kbuild.write_discovered_plan(default_plan, default_out)
  kbuild.write_discovered_plan(local_plan, local_out)
  assert default_out.read_text()? == local_out.read_text()?
  let makefile_hash = hash.sha256(fp"{root}/Makefile")?.hex()
  assert kbuild.plan_fingerprint_for_discovery(config, observed, "arm64", makefile_hash)? ==
    kbuild.plan_fingerprint(root, fp"{root}/.config", local_plan, "arm64")?
}

test test_kbuild_local_record_cache_reuses_and_invalidates [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-local-cache")?
  write_fixture(root)
  let config = kbuild.load_config(fp"{root}/.config")?
  let options = {
    progress: false,
    progress_every: 100,
    jobs: 1,
    local_records: true,
    local_record_cache: true,
    build_plan: true,
  }
  let first = kbuild.discover_plan_with_options(root, config, "arm64", options)?
  let second = kbuild.discover_plan_with_options(root, config, "arm64", options)?
  assert first.objects.len() == second.objects.len()

  let root_kbuild = fp"{root}/Kbuild"
  let original = root_kbuild.read_text()?
  root_kbuild.write(
    f"""{original}obj-y += cached.o
""",
  )
  let third = kbuild.discover_plan_with_options(root, config, "arm64", options)?
  assert contains_path(third.objects, "cached.o")
}

test test_kbuild_local_record_cache_binds_parsed_configuration [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-config-snapshot")?
  let config_path = fp"{root}/.config"
  fp"{root}/Kbuild".write("obj-$(CONFIG_TEST) += chosen.o\n")
  config_path.write("CONFIG_TEST=y\n")
  let enabled = kbuild.load_config(config_path)?
  config_path.write("# CONFIG_TEST is not set\n")
  let disabled = kbuild.load_config(config_path)?
  let options = {progress: false, progress_every: 100, jobs: 1, local_records: true, local_record_cache: true, build_plan: true}
  let first = kbuild.discover_plan_with_options(root, enabled, "x86", options)?
  assert contains_path(first.objects, "chosen.o")
  let second = kbuild.discover_plan_with_options(root, disabled, "x86", options)?
  assert ! contains_path(second.objects, "chosen.o")
}

test test_kbuild_rebuilds_legacy_local_records_after_make_semantics_change [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-legacy-records")?
  write_fixture(root)
  let config = kbuild.load_config(fp"{root}/.config")?
  let options = {progress: false, progress_every: 100, jobs: 1, local_records: true, local_record_cache: true, build_plan: true}
  let _ = kbuild.discover_plan_with_options(root, config, "arm64", options)?
  let cache = fp"{root}/.xsh-kbuild-local-records.json"
  let original = cache.read_text()?
  let stale = original.replace("init/main.o", with: "init/stale.o").replace("linux-local-records-v6", with: "linux-local-records-v5")
  assert stale != original
  cache.write(stale)
  let refreshed = kbuild.discover_plan_with_options(root, config, "arm64", options)?
  assert contains_path(refreshed.objects, "init/main.o")
  assert ! contains_path(refreshed.objects, "init/stale.o")
  assert "linux-local-records-v6" in cache.read_text()?
}

test test_kbuild_rebuilds_legacy_discovered_plan_cache [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-legacy-plan")?
  let cache = test.temp_dir(ctx, name: "linux-legacy-plan-cache")?
  write_fixture(root)
  cd (root) {
    env ({XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_LOCAL_RECORDS: "1",
      XSH_LINUX_KBUILD_LOCAL_RECORD_CACHE: "1", XSH_LINUX_KBUILD_DISCOVER_JOBS: "1",
      XSH_LINUX_KBUILD_TRUST_PLAN_CACHE: "0", XSH_LINUX_KBUILD_FORCE_DISCOVER: "0",
      XSH_LINUX_KBUILD_USE_PLAN_TEXT_INLINE: "", XSH_LINUX_KBUILD_USE_PLAN_TEXT: "", XSH_LINUX_KBUILD_USE_PLAN: ""}) {
      let _ = linux_shared.cached_package_plan("arm64")?
      for plan_file in [p".xsh-kbuild-plan.json", fp"{cache}/linux-arm64.plan.json"] {
        let original = plan_file.read_text()?
        let stale = original.replace("init/main.o", with: "init/stale.o")
        assert stale != original
        plan_file.write(stale)
      }
      for fingerprint in [p".xsh-kbuild-plan.fingerprint", fp"{cache}/linux-arm64.plan.fingerprint"] {
        let current = fingerprint.read_text()?
        fingerprint.write(current.replace("linux-kbuild-plan-fingerprint-v14", with: "linux-kbuild-plan-fingerprint-v13"))
      }
      let refreshed = linux_shared.cached_package_plan("arm64")?
      assert contains_path(refreshed.objects, "init/main.o")
      assert ! contains_path(refreshed.objects, "init/stale.o")
      assert "linux-kbuild-plan-fingerprint-v14" in p".xsh-kbuild-plan.fingerprint".read_text()?
      for plan_file in [p".xsh-kbuild-plan.json", fp"{cache}/linux-arm64.plan.json"] {
        let original = plan_file.read_text()?
        plan_file.write(original.replace("init/main.o", with: "init/stale.o"))
      }
      let repaired = linux_shared.cached_package_plan("arm64")?
      assert contains_path(repaired.objects, "init/main.o")
      assert ! contains_path(repaired.objects, "init/stale.o")
    }
  }
}

test test_kbuild_plan_cache_distinguishes_source_architectures [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-plan-arch-change")?
  let cache = test.temp_dir(ctx, name: "linux-plan-arch-cache")?
  fp"{root}/.config".write("")
  fp"{root}/Makefile".write("")
  fp"{root}/Kbuild".write("""ifeq ($(SRCARCH),arm64)
obj-y += arm.o
else
obj-y += x86.o
endif
""")
  cd (root) {
    env ({XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_LOCAL_RECORDS: "1",
      XSH_LINUX_KBUILD_LOCAL_RECORD_CACHE: "1", XSH_LINUX_KBUILD_DISCOVER_JOBS: "1",
      XSH_LINUX_KBUILD_TRUST_PLAN_CACHE: "0", XSH_LINUX_KBUILD_FORCE_DISCOVER: "0",
      XSH_LINUX_KBUILD_USE_PLAN_TEXT_INLINE: "", XSH_LINUX_KBUILD_USE_PLAN_TEXT: "", XSH_LINUX_KBUILD_USE_PLAN: ""}) {
      let arm = linux_shared.cached_package_plan("arm64")?
      assert contains_path(arm.objects, "arm.o")
      let x86 = linux_shared.cached_package_plan("x86")?
      assert contains_path(x86.objects, "x86.o")
      assert ! contains_path(x86.objects, "arm.o")
    }
  }
}

test test_kbuild_plan_cache_invalidates_nested_and_included_makefiles [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-plan-input-change")?
  let cache = test.temp_dir(ctx, name: "linux-plan-input-cache")?
  write_fixture(root)
  let nested = fp"{root}/init/Kbuild"
  nested.write(nested.read_text()? + "include $(src)/extra.include\n")
  let included = fp"{root}/init/extra.include"
  included.write("obj-y += included-before.o\n")
  cd (root) {
    env ({XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_LOCAL_RECORDS: "1",
      XSH_LINUX_KBUILD_LOCAL_RECORD_CACHE: "1", XSH_LINUX_KBUILD_DISCOVER_JOBS: "1",
      XSH_LINUX_KBUILD_TRUST_PLAN_CACHE: "0", XSH_LINUX_KBUILD_FORCE_DISCOVER: "0",
      XSH_LINUX_KBUILD_USE_PLAN_TEXT_INLINE: "", XSH_LINUX_KBUILD_USE_PLAN_TEXT: "", XSH_LINUX_KBUILD_USE_PLAN: ""}) {
      let first = linux_shared.cached_package_plan("arm64")?
      assert contains_path(first.objects, "init/included-before.o")
      included.write("obj-y += included-after.o\n")
      let second = linux_shared.cached_package_plan("arm64")?
      assert contains_path(second.objects, "init/included-after.o")
      assert ! contains_path(second.objects, "init/included-before.o")
      nested.write(nested.read_text()? + "obj-y += nested-added.o\n")
      let third = linux_shared.cached_package_plan("arm64")?
      assert contains_path(third.objects, "init/nested-added.o")
    }
  }
}

pure archived_objects(plan: kbuild.BuiltinArchivePlan, archive: Str) -> List[Str] {
  let members: List[Str] = collect {
    for task in plan.tasks {
      continue unless task.name == archive

      for input in task.inputs {
        if input.name == "built-in.a" {
          yield @archived_objects(plan, input.display())
        } else {
          yield input.display()
        }
      }
    }
  }

  members
}

proc write_descent_fixture(root: Path) {
  for {file, body} in [
    {
      file: "Kbuild",
      body: """obj-y += first.o arch/$(SRCARCH)/ kernel/
obj-y += $(ARCH_LIB)
obj-y += drivers/ $(ARCH_DRIVERS)
""",
    },
    {file: "arch/x86/Kbuild", body: "obj-y += platform/pvh/ kernel/ platform/\n"},
    {file: "arch/x86/platform/Makefile", body: "obj-y += quirk.o\n"},
    {file: "arch/x86/platform/pvh/Makefile", body: "obj-y += enlighten.o\n"},
    {file: "arch/x86/kernel/Makefile", body: "obj-y += setup.o\n"},
    {file: "arch/x86/lib/Makefile", body: "obj-y += msr.o\nlib-y += memcpy.o delay.o\n"},
    {file: "arch/x86/pci/Makefile", body: "obj-y += legacy.o\n"},
    {file: "arch/x86/power/Makefile", body: "obj-y += cpu.o\n"},
    {file: "arch/x86/video/Makefile", body: "obj-y += video-common.o\n"},
    {file: "arch/arm64/Kbuild", body: "obj-y += kernel/ platform/pvh/ platform/\n"},
    {file: "arch/arm64/platform/Makefile", body: "obj-y += quirk.o\n"},
    {file: "arch/arm64/platform/pvh/Makefile", body: "obj-y += enlighten.o\n"},
    {file: "arch/arm64/kernel/Makefile", body: "obj-y += setup.o pi/ rsi.o\n"},
    {file: "arch/arm64/kernel/pi/Makefile", body: "obj-y += map.o\n"},
    {file: "arch/arm64/lib/Makefile", body: "obj-y += insn.o\nlib-y += memcpy.o delay.o\n"},
    {file: "kernel/Makefile", body: "obj-y += fork.o\n"},
    {file: "lib/Makefile", body: "obj-y += devres.o\nlib-y += string.o ctype.o\n"},
    {file: "drivers/Makefile", body: "obj-y += early.o acpi/ late.o\n"},
    {file: "drivers/acpi/Makefile", body: "obj-y += acpica/ bus.o\n"},
    {file: "drivers/acpi/acpica/Makefile", body: "obj-y += dsargs.o\n"},
  ] {
    let makefile = fp"{root}/{file}"
    makefile.parent.mkdir()
    makefile.write(body)

    for word in body.words() {
      if word.ends_with(".o") {
        fp"{makefile.parent}/{word.replace(".o", with: ".c")}".write("int unused;\n")
      }
    }
  }

  fp"{root}/.config".write("")
  fp"{root}/Makefile".write("")
}

test test_kbuild_links_objects_in_makefile_descent_order [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-descent")?
  let cache = test.temp_dir(ctx, name: "linux-kbuild-descent-cache")?
  write_descent_fixture(root)
  let config = kbuild.load_config(fp"{root}/.config")?

  for {srcarch, triple, builtin, libraries} in [
    {
      srcarch: "x86",
      triple: "x86_64-linux-gnu",
      builtin: [
        "first.o", "arch/x86/platform/pvh/enlighten.o", "arch/x86/kernel/setup.o", "arch/x86/platform/quirk.o",
        "kernel/fork.o", "lib/devres.o", "arch/x86/lib/msr.o", "drivers/early.o", "drivers/acpi/acpica/dsargs.o",
        "drivers/acpi/bus.o", "drivers/late.o", "arch/x86/pci/legacy.o", "arch/x86/power/cpu.o",
        "arch/x86/video/video-common.o",
      ],
      libraries: ["lib/ctype.o", "lib/string.o", "arch/x86/lib/delay.o", "arch/x86/lib/memcpy.o"],
    },
    {
      srcarch: "arm64",
      triple: "aarch64-linux-gnu",
      builtin: [
        "first.o", "arch/arm64/kernel/setup.o", "arch/arm64/kernel/pi/map.o", "arch/arm64/kernel/rsi.o",
        "arch/arm64/platform/pvh/enlighten.o", "arch/arm64/platform/quirk.o", "kernel/fork.o", "arch/arm64/lib/insn.o",
        "lib/devres.o", "drivers/early.o", "drivers/acpi/acpica/dsargs.o", "drivers/acpi/bus.o", "drivers/late.o",
      ],
      libraries: ["arch/arm64/lib/delay.o", "arch/arm64/lib/memcpy.o", "lib/ctype.o", "lib/string.o"],
    },
  ] {
    let options = {progress: false, progress_every: 100, jobs: 1, local_records: false, local_record_cache: false, build_plan: true}
    let scanned = kbuild.discover_with_inputs(root, config, srcarch, options)?
    let recorded = kbuild.discover_plan_with_options(root, config, srcarch, {...options, jobs: 4, local_records: true})?
    let by_name = scanned.records |> sort-by .dir

    for plan in [scanned.plan, recorded, kbuild.plan_from_record_values(by_name)?] {
      test.eq([obj.display() for obj in plan.objects].join(" "), builtin.join(" "))
      test.eq([obj.display() for obj in plan.lib_objects].join(" "), libraries.join(" "))

      cd (root) {
        let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", triple, [], [], [])?
        assert archive_plan.missing_sources.is_empty()
        test.eq(
          [input.display() for input in archive_plan.link_inputs].join(" "),
          [f".xsh-kbuild/obj/{obj}" for obj in builtin.extend(libraries)].join(" "),
        )
        test.eq(
          archived_objects(archive_plan, ".xsh-kbuild/built-in.a").join(" "),
          [f".xsh-kbuild/obj/{obj}" for obj in builtin].join(" "),
        )
      }
    }
  }
}

test test_kbuild_links_page_table_formats_where_iommu_lists_them [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-iommu")?
  let cache = test.temp_dir(ctx, name: "linux-kbuild-iommu-cache")?
  fp"{root}/drivers/iommu/generic_pt/fmt".mkdir()
  fp"{root}/.config".write(
    """CONFIG_IOMMU_PT_AMDV1=y
CONFIG_IOMMU_PT_VTDSS=y
CONFIG_IOMMU_PT_X86_64=y
""",
  )
  fp"{root}/Makefile".write("")
  fp"{root}/Kbuild".write("obj-y += drivers/iommu/ last.o\n")
  fp"{root}/drivers/iommu/Makefile".write("obj-y += first.o generic_pt/fmt/ iommu.o\n")
  fp"{root}/drivers/iommu/generic_pt/fmt/Makefile".write("$(eval $(call create_format,amdv1,y))\n")
  let names = [
    "drivers/iommu/first.o", "drivers/iommu/generic_pt/fmt/iommu_amdv1.o", "drivers/iommu/generic_pt/fmt/iommu_vtdss.o",
    "drivers/iommu/generic_pt/fmt/iommu_x86_64.o", "drivers/iommu/iommu.o", "last.o",
  ]
  for obj in names {
    fp"{root}/{obj.replace(".o", with: ".c")}".write("int unused;\n")
  }
  let config = kbuild.load_config(fp"{root}/.config")?
  let discovered = kbuild.discover_plan(root, config, "x86")?

  cd (root) {
    let plan = kbuild.refresh_x86_kernel_config_objects(config, discovered)?
    test.eq([obj.display() for obj in plan.objects].join(" "), names.join(" "))
    let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    let linked = [f".xsh-kbuild/obj/{obj}" for obj in names].join(" ")
    test.eq([input.display() for input in archive_plan.link_inputs].join(" "), linked)
    test.eq(archived_objects(archive_plan, ".xsh-kbuild/built-in.a").join(" "), linked)
  }
}

test test_builtin_initramfs_is_the_same_whenever_it_is_built [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-builtin-initramfs")?
  fp"{root}/usr".mkdir()
  fp"{root}/usr/default_cpio_list".write("dir /root 0700 0 0\n")
  fp"{root}/usr/gen_init_cpio.c".write("")
  let compiler = fp"{root}/cc"
  compiler.write("#!/bin/sh\ncp generator \"$3\"\n", mode: 0o755)
  fp"{root}/generator".write(
    """#!/bin/sh
stamp=$(cat clock)
if [ "$1" = -t ]; then stamp=$2; shift 2; fi
echo "mtime $stamp"
cat "$1"
""",
    mode: 0o755,
  )

  cd (root) {
    p"clock".write("1800000001")
    linux_shared.write_default_builtin_initramfs(compiler)
    let first = p"usr/initramfs_inc_data".read_text()?
    p"clock".write("1800000002")
    linux_shared.write_default_builtin_initramfs(compiler)
    assert "dir /root 0700 0 0" in first
    test.eq(p"usr/initramfs_inc_data".read_text()?, first)
  }
}

test test_kbuild_writes_text_plan [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-text")?
  let out = test.temp_path(ctx, name: "plan.json")
  write_fixture(root)
  let plan = kbuild.write_plan(root, fp"{root}/.config", out, "arm64")?
  let stored = out.read_text()?
  assert "obj\tinit/main.o" in stored
  let loaded = kbuild.read_discovered_plan(out)?
  assert loaded.objects.len() == plan.objects.len()
  assert contains_path(loaded.objects, "init/main.o")
}

test test_kbuild_expands_nested_make_functions_and_replaces_object_assignments [fs, error] { |ctx|
  for mode in ["flat", "conditional"] {
    let root = test.temp_dir(ctx, name: f"linux-kbuild-make-functions-{mode}")?
    fp"{root}/.config".write("CONFIG_TEST=y\n")
    let assignments = """obj-y := one.o café.o
obj-y := $(patsubst %.o,%.pi.o,$(obj-y))
lib-y := core.o
lib-y := $(patsubst %.o,%.stub.o,$(lib-y))
vdsos-y := 64 x32 café
obj-y += $(foreach x,$(vdsos-y),café$(x)-image.o)
obj-y += $(addprefix sub/, \\
		two.o \\
		three.o \\
		)
empty-y :=
empty-y ?= unwanted.o
obj-y += $(empty-y)
"""
    let source = if mode == "conditional" { "ifeq ($(CONFIG_TEST),y)\n" + assignments + "endif\n" } else { assignments }
    fp"{root}/Kbuild".write(source)
    let config = kbuild.load_config(fp"{root}/.config")?
    let plan = kbuild.discover_plan(root, config, "x86")?
    assert [item.display() for item in plan.objects] == ["one.pi.o", "café.pi.o", "café64-image.o", "caféx32-image.o", "cafécafé-image.o", "sub/two.o", "sub/three.o"]
    assert [item.display() for item in plan.lib_objects] == ["core.stub.o"]
    assert plan.unsupported.is_empty(), plan.unsupported.join("\n")
  }
}

test test_kbuild_simple_assignments_replace_prior_object_lists [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-kbuild-simple-assignments")?
  fp"{root}/.config".write("")
  fp"{root}/Kbuild".write("""obj-y := discarded.o
obj-y := retained.o
obj-y += appended.o
lib-y := old.o
lib-y := new.o
""")
  let config = kbuild.load_config(fp"{root}/.config")?
  let plan = kbuild.discover_plan(root, config, "x86")?
  assert [item.display() for item in plan.objects] == ["retained.o", "appended.o"]
  assert [item.display() for item in plan.lib_objects] == ["new.o"]
  assert plan.unsupported.is_empty(), plan.unsupported.join("\n")
}

test test_kbuild_constructs_builtin_archive_tasks [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-archive-tasks")?
  let cache = test.temp_dir(ctx, name: "linux-archive-cache")?
  write_fixture(root)

  fp"{root}/core.c".write(
    """int core(void) { return 0; }
""",
  )

  fp"{root}/libhelper.c".write(
    """int libhelper(void) { return 0; }
""",
  )

  fp"{root}/hyperv.c".write(
    """int hyperv(void) { return 0; }
""",
  )

  fp"{root}/conditional.c".write(
    """int conditional(void) { return 0; }
""",
  )

  fp"{root}/combo-a.c".write(
    """int combo_a(void) { return 0; }
""",
  )

  fp"{root}/combo-b.c".write(
    """int combo_b(void) { return 0; }
""",
  )

  fp"{root}/init/main.c".write(
    """int init_main(void) { return 0; }
""",
  )

  fp"{root}/init/lib/helper.S".write(
    """.text
""",
  )

  fp"{root}/fs/proc/task_mmu.c".write(
    """int task_mmu(void) { return 0; }
""",
  )

  fp"{root}/fs/proc/inode.c".write(
    """int proc_inode(void) { return 0; }
""",
  )

  fp"{root}/fs/devpts/inode.c".write(
    """int devpts_inode(void) { return 0; }
""",
  )

  fp"{root}/fs/ramfs/inode.c".write(
    """int ramfs_inode(void) { return 0; }
""",
  )

  fp"{root}/fs/ramfs/file-mmu.c".write(
    """int ramfs_file_mmu(void) { return 0; }
""",
  )

  fp"{root}/mm/mm.c".write(
    """int mm(void) { return 0; }
""",
  )

  fp"{root}/block/blk-core.c".write(
    """int blk_core(void) { return 0; }
""",
  )

  fp"{root}/net/ipv4.c".write(
    """int ipv4(void) { return 0; }
""",
  )

  fp"{root}/arch/arm64/kernel/head.S".write(
    """.text
""",
  )

  let config = kbuild.load_config(fp"{root}/.config")?
  let plan = kbuild.discover_plan(root, config, "arm64")?

  cd (root) {
    let archive_plan = test_builtin_archive_plan(
      cache,
      plan,
      p"/usr/bin/cc",
      "aarch64-linux-gnu",
      ["-D__KERNEL__", "-O2", "-mgeneral-regs-only", "-mbranch-protection=pac-ret"],
      [],
      [
        "-Iinclude",
        "-nostdinc",
        "-include",
        "include/linux/compiler-version.h",
        "-include",
        "include/linux/kconfig.h",
        "-include",
        "include/generated/utsversion.h",
        "-include",
        "include/linux/compiler_types.h",
      ],
    )?

    assert archive_plan.missing_sources.is_empty()
    assert archive_plan.generated_objects.is_empty()
    assert archive_plan.tasks.len() == 29
    assert contains_path(archive_plan.archives, ".xsh-kbuild/built-in.a")
    assert contains_path(archive_plan.archives, ".xsh-kbuild/lib.a")
    assert contains_path(archive_plan.archives, ".xsh-kbuild/init/built-in.a")
    assert contains_path(archive_plan.archives, ".xsh-kbuild/init/lib/built-in.a")
    let report = fp"{root}/archive-plan.json"
    kbuild.write_archive_plan_report(archive_plan, report)
    let stored = json.read(report)?.require(ArchivePlanReport)?
    let {task_count, tasks, ..} = stored
    assert task_count == archive_plan.tasks.len()
    assert tasks.len() == archive_plan.tasks.len()
    let first = tasks[0]
    let {argv, outputs, ..} = first
    assert ! argv.is_empty()
    assert ! outputs.is_empty()
    var saw_asm = false

    for task in archive_plan.tasks {
      if task.name == ".xsh-kbuild/obj/init/lib/helper.o" {
        saw_asm = true
        let asm_argv = make.argv_text(task.argv)?
        assert "-D__ASSEMBLY__" in asm_argv
        assert "-fno-PIE" in asm_argv
        assert "-DKASAN_SHADOW_SCALE_SHIFT=" in asm_argv
        assert "-nostdinc" in asm_argv
        assert "include/linux/compiler-version.h" in asm_argv
        assert "include/linux/kconfig.h" in asm_argv
        assert "-O2" in asm_argv == false
        assert "-mgeneral-regs-only" in asm_argv == false
        assert "-mbranch-protection=pac-ret" in asm_argv == false
        assert "include/generated/utsversion.h" in asm_argv == false
        assert "include/linux/compiler_types.h" in asm_argv
      }
    }

    assert saw_asm
  }
}

test test_kbuild_plans_pi_relacheck_after_objcopy [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-pi-relacheck")?
  let cache = test.temp_dir(ctx, name: "linux-pi-cache")?
  fp"{root}/arch/arm64/kernel/pi".mkdir()
  fp"{root}/.config".write("")

  fp"{root}/Kbuild".write(
    """obj-y += arch/arm64/kernel/pi/
""",
  )

  fp"{root}/arch/arm64/kernel/pi/Makefile".write(
    """obj-y += idreg-override.pi.o
""",
  )

  fp"{root}/arch/arm64/kernel/pi/idreg-override.c".write(
    """int idreg_override;
""",
  )

  fp"{root}/arch/arm64/kernel/pi/relacheck.c".write(
    """int main(int argc, char **argv) { return argc < 3; }
""",
  )

  cd (root) {
    let config = kbuild.load_config(p".config")?
    let plan = kbuild.discover_plan(p".", config, "arm64")?

    let archive_plan = test_builtin_archive_plan(
      cache,
      plan,
      p"/usr/bin/cc",
      "aarch64-linux-gnu",
      ["-fno-function-sections", "-fno-data-sections"],
      [],
      [],
    )?

    let relacheck = ".xsh-kbuild/host/arch/arm64/kernel/pi/relacheck"
    let pi_object = p".xsh-kbuild/obj/arch/arm64/kernel/pi/idreg-override.pi.o"
    let relacheck_task_name = f"{pi_object}:relacheck"
    var saw_build_task = false
    var saw_check_task = false
    var saw_archive_dep = false

    for task in archive_plan.tasks {
      if task.name == relacheck {
        saw_build_task = true
      }

      if task.name == relacheck_task_name {
        saw_check_task = true
        assert relacheck in task.argv
        assert pi_object.display() in task.argv
        assert fp"{pi_object}.relacheck.cmd" in task.outputs
        assert pi_object.display() in task.deps
        assert relacheck in task.deps
      }

      if task.name == ".xsh-kbuild/arch/arm64/kernel/pi/built-in.a" {
        saw_archive_dep = relacheck_task_name in task.deps
      }
    }

    assert saw_build_task
    assert saw_check_task
    assert saw_archive_dep
  }
}

test test_kbuild_declares_the_files_an_assembly_source_embeds [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-embedded-files")?
  let cache = test.temp_dir(ctx, name: "linux-embedded-cache")?
  fp"{root}/usr".mkdir()
  fp"{root}/.config".write("")
  fp"{root}/Kbuild".write("obj-y += usr/\n")
  fp"{root}/usr/Makefile".write("obj-y += initramfs_data.o\n")
  fp"{root}/usr/initramfs_data.S".write(".incbin \"usr/initramfs_inc_data\"\n")
  cd (root) {
    let plan = kbuild.discover_plan(p".", kbuild.load_config(p".config")?, "x86")?
    let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    let inputs = [task.inputs for task in archive_plan.tasks if p".xsh-kbuild/obj/usr/initramfs_data.o" in task.outputs]
    assert inputs == [[p"usr/initramfs_data.S", p"usr/initramfs_inc_data"]]
  }
}

const FAKE_COMPILER = r"""for path in args[2..] {
  let _ = Path(path).read_text()?
}
Path(args[1]).write("object")
"""

test test_kbuild_confines_x86_package_builds_by_default [error] {
  assert confine.wanted("", "/build", "x86_64")?
  assert ! confine.wanted("", "/build", "aarch64")?
  assert ! confine.wanted("", "", "x86_64")?
  assert ! confine.wanted("0", "/build", "x86_64")?
  assert confine.wanted("1", "/build", "aarch64")?
  assert confine.wanted("yes", "/build", "x86_64") is Err(_)
}

test test_kbuild_confined_tasks_read_only_what_they_declare [fs, process, env, error] { |ctx|
  if system.uname()?.sysname != "Linux" {
    test.skip("confinement is Linux-only")
    return
  }
  let root = test.temp_dir(ctx, name: "linux-confined")?
  let tools = fp"{root}/build-root"
  let tree = fp"{root}/source"
  let compiler = fp"{tools}/usr/bin/cc.xsh"
  for {path, text} in [
    {path: compiler, text: FAKE_COMPILER},
    {path: fp"{tools}/usr/bin/xsht-config.ini", text: ""},
    {path: fp"{tree}/include/shared.h", text: "header"},
    {path: fp"{tree}/usr/data.S", text: "source"},
    {path: fp"{tree}/usr/beside.h", text: "header"},
    {path: fp"{tree}/usr/embedded", text: "data"},
    {path: fp"{tree}/mm/internal.h", text: "header"},
    {path: fp"{tree}/mm/vma.h", text: "header"},
    {path: fp"{tree}/fs/file.c", text: "source"},
  ] {
    path.parent.mkdir()
    path.write(text)
  }
  fs.install(ctx.xsh_bin, fp"{tools}/usr/bin/xsh", 0o755)
  let modules = path.absolute(p".")?
  cd (tree) {
    env ({XSH_LINUX_KBUILD_CONFINE: "1", XSH_PM_BUILD_ROOT: tools.display(), XSH_MODULE_PATH: modules.display()}) {
      for {source, reads, declared, allowed} in [
        {source: p"usr/data.S", reads: ["usr/data.S", "usr/beside.h", "include/shared.h"], declared: false, allowed: true},
        {source: p"usr/data.S", reads: ["usr/embedded"], declared: false, allowed: false},
        {source: p"usr/data.S", reads: ["usr/embedded"], declared: true, allowed: true},
        {source: p"usr/data.S", reads: ["mm/internal.h"], declared: false, allowed: false},
        {source: p"fs/file.c", reads: ["fs/file.c", "mm/internal.h"], declared: false, allowed: true},
        {source: p"fs/file.c", reads: ["usr/beside.h"], declared: false, allowed: false},
      ] {
        let out = p"obj/out.o"
        let compile: make.MakeTask = {
          name: "compile", outputs: [out], inputs: [source, @[p"usr/embedded" for _ in range(1) if declared]], deps: [],
          argv: [fp"{tools}/usr/bin/xsh", compiler, "--", "-Iinclude", out, @reads],
          cwd: p".", env: {}, depfile: p"obj/out.o.d", stamp: p"",
        }
        let result = kbuild.run_archive_tasks_output([compile], out)
        assert result is Ok(_) == allowed, f"{source} reads {reads.join(" ")}"
      }
    }
  }
}

test test_kbuild_runs_archive_plan_output_from_json [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-archive-runner")?
  let first = fp"{root}/first.txt"
  let second = fp"{root}/second.txt"
  let unused = fp"{root}/unused.txt"
  let source = fp"{root}/source.txt"
  let calls = fp"{root}/calls.txt"
  let plan = fp"{root}/archive-plan.json"
  let no_strings: List[Str] = []
  source.write("first")

  json.write(
    plan,
    {
      archives: no_strings,
      generated_objects: no_strings,
      missing_sources: no_strings,
      task_count: 3,
      tasks: [
        {
          name: "first",
          outputs: [
            first.display(),
          ],
          inputs: [source.display()],
          deps: no_strings,
          argv: [
            "/bin/sh",
            "-c",
            f"cat {source} > {first}; printf 'first\\n' >> {calls}",
          ],
          env: {},
          cwd: root.display(),
          depfile: "",
          stamp: fp"{root}/first.cmd".display(),
        },
        {
          name: "second",
          outputs: [
            second.display(),
          ],
          inputs: [
            first.display(),
          ],
          deps: [
            "first",
          ],
          argv: [
            "/bin/sh",
            "-c",
            f"cat {first} > {second}; printf second >> {second}; printf 'second\\n' >> {calls}",
          ],
          env: {},
          cwd: root.display(),
          depfile: "",
          stamp: fp"{root}/second.cmd".display(),
        },
        {
          name: "unused",
          outputs: [unused.display()],
          inputs: no_strings,
          deps: no_strings,
          argv: ["/bin/sh", "-c", f"printf unused > {unused}"],
          env: {},
          cwd: root.display(),
          depfile: "",
          stamp: fp"{root}/unused.cmd".display(),
        },
      ],
    },
  )

  kbuild.run_archive_plan_output(plan, second, 1)
  assert first.read_text()? == "first"
  assert second.read_text()? == "firstsecond"
  assert ! unused.exists()?
  assert calls.read_text()? == "first\nsecond\n"
  kbuild.run_archive_plan_output(plan, second, 1)
  assert calls.read_text()? == "first\nsecond\n"
  fs.set_times(second, mtime_sec: 4039372800)
  source.write("changed")
  fs.set_times(source, mtime_sec: 4070908800)
  kbuild.run_archive_plan_output(plan, second, 1)
  assert first.read_text()? == "changed"
  assert second.read_text()? == "changedsecond"
  assert calls.read_text()? == "first\nsecond\nfirst\nsecond\n"
  assert ! unused.exists()?
  let archive_plan: kbuild.BuiltinArchivePlan = kbuild.BuiltinArchivePlan(
    tasks: [
      {name: "first", outputs: [first], inputs: [source], deps: [], argv: ["/bin/true"], cwd: root,
        env: {}, depfile: p"", stamp: p""},
      {name: "second", outputs: [second], inputs: [first], deps: ["first"], argv: ["/bin/true"], cwd: root,
        env: {}, depfile: p"", stamp: p""},
      {name: "unused", outputs: [unused], inputs: [], deps: [], argv: ["/bin/true"], cwd: root,
        env: {}, depfile: p"", stamp: p""},
    ],
    task_specs: [],
    task_count: 3,
    archives: [],
    link_inputs: [],
    missing_sources: [],
    generated_objects: [],
    duplicate_outputs: [],
  )
  cd (root) {
    env ({XSH_LINUX_KBUILD_STOP_AFTER: "plan", XSH_LINUX_KBUILD_JOBS: "1"}) {
      match linux_shared.run_targeted_kbuild_outputs(archive_plan, second.display()) {
        Ok(_) => test.fail("plan stop unexpectedly succeeded")
        Err(kbuild.ScriptError.Failed {kind, message}) => {
          assert kind == "linux-kbuild-stopped"
          assert message == "stopped after plan"
        }
        Err(problem) => test.fail(f"unexpected plan stop error: {problem.message}")
      }
    }
    let report = json.read(p".xsh-kbuild-archive-plan.json")?.require(ArchivePlanReport)?
    assert report.task_count == 3
    assert report.tasks.len() == 3
  }
  assert calls.read_text()? == "first\nsecond\nfirst\nsecond\n"
}

test test_kbuild_plans_x86_efi_stub_objects [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-efi-stub-plan")?
  let cache = test.temp_dir(ctx, name: "linux-efi-stub-cache")?
  let worker = path.absolute(p"packages/linux/kbuild-archive-analysis-worker.xsh")?
  let recipe = path.absolute(p"packages/linux")?
  let xsh_bin = process.which("xsh")?
  fp"{root}/drivers/firmware/efi/libstub".mkdir()
  fp"{root}/lib".mkdir()
  fp"{root}/.config".write("CONFIG_X86=y\n")
  fp"{root}/drivers/firmware/efi/libstub/Makefile".write("CFLAGS_gop.o := -DGOP_FLAG\n")
  fp"{root}/drivers/firmware/efi/libstub/gop.c".write("int gop(void) { return 0; }\n")
  fp"{root}/lib/ctype.c".write("int ctype(void) { return 0; }\n")
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p".", p"drivers/firmware/efi/libstub"], objects: [],
    lib_objects: [p"drivers/firmware/efi/libstub/gop.stub.o", p"drivers/firmware/efi/libstub/lib-ctype.stub.o",
      p"drivers/firmware/efi/libstub/missing.stub.o"],
    archive_owners: [], composites: [], unsupported: [],
  )
  env ({XSH_PM_RECIPE_DIR: recipe.display()}) {
  cd (root) {
    let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    assert archive_plan.missing_sources == [p"drivers/firmware/efi/libstub/missing.stub.o"]
    let parallel = test_builtin_archive_plan_with_workers(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [], 2, xsh_bin, worker)?
    assert parallel.missing_sources == archive_plan.missing_sources
    assert parallel.task_count == archive_plan.task_count
    assert parallel.link_inputs == archive_plan.link_inputs
    for index in range(archive_plan.tasks.len()) {
      assert parallel.tasks[index].name == archive_plan.tasks[index].name
      assert parallel.tasks[index].deps == archive_plan.tasks[index].deps
      assert make.argv_text(parallel.tasks[index].argv)? == make.argv_text(archive_plan.tasks[index].argv)?
    }
    env ({XSH_LINUX_KBUILD_ARCHIVE_ONLY: "1"}) {
      let compact = test_builtin_archive_plan_with_workers(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [], 2, xsh_bin, worker)?
      assert compact.task_count == archive_plan.task_count
      assert compact.link_inputs == archive_plan.link_inputs
      assert compact.missing_sources == archive_plan.missing_sources
    }
    let other_arch = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "aarch64-linux-gnu", [], [], [])?
    assert other_arch.missing_sources == plan.lib_objects
    for stem in ["gop", "lib-ctype"] {
      let base = f".xsh-kbuild/obj/drivers/firmware/efi/libstub/{stem}.o"
      let output = f".xsh-kbuild/obj/drivers/firmware/efi/libstub/{stem}.stub.o"
      var saw_compile = false
      var saw_copy = false
      for task in archive_plan.tasks {
        if task.name == base {
          saw_compile = true
          let argv = make.argv_text(task.argv)?
          assert "-fPIC" in argv
          assert "-fpie" not in argv
          if stem == "gop" { assert "-DGOP_FLAG" in argv }
          let expected = if stem == "gop" { p"drivers/firmware/efi/libstub/gop.c" } else { p"lib/ctype.c" }
          assert expected in task.inputs
        }
        if task.name == output {
          saw_copy = true
          assert task.deps == [base]
          let helper = fp"{recipe}/efi-stubcopy.xsh"
          assert helper in task.inputs
          assert make.argv_text(task.argv)? == ["xsh", helper.display(), "--", base, output, helper.display(), hash.sha256(helper)?.hex()]
        }
      }
      assert saw_compile and saw_copy
    }
  }
  }?
}

test test_kbuild_archive_plan_cache_binds_efi_stub_helper [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-efi-helper-plan")?
  let cache = test.temp_dir(ctx, name: "linux-efi-helper-cache")?
  let recipe = test.temp_dir(ctx, name: "linux-efi-helper-recipe")?
  let helper = fp"{recipe}/efi-stubcopy.xsh"
  let fake = fp"{root}/fake-tools"
  fake.mkdir()
  fp"{fake}/xsh".write("#!/bin/sh\nprintf x >> \"$(dirname \"$0\")/calls\"\nexec /bin/cp \"$3\" \"$4\"\n", mode: 0o755)
  helper.write(p"packages/linux/efi-stubcopy.xsh".read_text()?)
  fs.set_times(helper, mtime_sec: 1000000000)
  fp"{recipe}/kbuild-archive-analysis-worker.xsh".write(p"packages/linux/kbuild-archive-analysis-worker.xsh".read_text()?)
  fp"{root}/drivers/firmware/efi/libstub".mkdir()
  fp"{root}/.config".write("CONFIG_X86=y\n")
  fp"{root}/Makefile".write("")
  fp"{root}/Kbuild".write("")
  fp"{root}/drivers/firmware/efi/libstub/Makefile".write("")
  fp"{root}/drivers/firmware/efi/libstub/gop.c".write("int gop(void) { return 0; }\n")
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p".", p"drivers/firmware/efi/libstub"], objects: [],
    lib_objects: [p"drivers/firmware/efi/libstub/gop.stub.o"],
    archive_owners: [], composites: [], unsupported: [],
  )
  env ({XSH_PM_RECIPE_DIR: recipe.display(), XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(),
    XSH_LINUX_KBUILD_COMPILE_FLAGS_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_REUSE_ARCHIVE_PLAN: "1",
    XSH_LINUX_KBUILD_ARCHIVE_ANALYSIS_JOBS: "1", XSH_LINUX_KBUILD_FORCE_ARCHIVES: "0",
    PATH: f"{fake}:{e"PATH" ?? ""}"}) {
    cd (root) {
      let first = linux_shared.cached_archive_plan(plan, p"/usr/bin/cc", "x86", "x86_64-linux-gnu", [], [])?
      assert first.missing_sources.is_empty()
      let base = p".xsh-kbuild/obj/drivers/firmware/efi/libstub/gop.o"
      let output = p".xsh-kbuild/obj/drivers/firmware/efi/libstub/gop.stub.o"
      base.parent.mkdir()
      base.write("compiled object\n")
      let copies = [task for task in first.tasks if task.name == output.display()]
      assert copies.len() == 1
      make.run_tasks([{...copies[0], deps: []}], 1)
      make.run_tasks([{...copies[0], deps: []}], 1)
      assert fp"{fake}/calls".read_text()? == "x"
      let fingerprint = p".xsh-kbuild-archive-plan.fingerprint"
      let before = fingerprint.read_text()?
      helper.write(helper.read_text()? + "\n")
      fs.set_times(helper, mtime_sec: 1000000000)
      let second = linux_shared.cached_archive_plan(plan, p"/usr/bin/cc", "x86", "x86_64-linux-gnu", [], [])?
      assert second.missing_sources.is_empty()
      assert fingerprint.read_text()? != before
      let changed_copies = [task for task in second.tasks if task.name == output.display()]
      assert changed_copies.len() == 1
      make.run_tasks([{...changed_copies[0], deps: []}], 1)
      assert fp"{fake}/calls".read_text()? == "xx"
      helper.remove(missing_ok: false)
      match linux_shared.cached_archive_plan(plan, p"/usr/bin/cc", "x86", "x86_64-linux-gnu", [], []) {
        Ok(_) => test.fail("missing EFI stub helper unexpectedly reused a cached plan")
        Err(kbuild.ScriptError.Failed {kind, ..}) => assert kind == "linux-recipe-helper"
        Err(problem) => test.fail(f"unexpected helper error: {problem.message}")
      }
    }
  }?
}

test test_kbuild_reports_missing_builtin_archive_sources [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-archive-missing")?
  let cache = test.temp_dir(ctx, name: "linux-missing-cache")?

  fp"{root}/present.c".write(
    """int present(void) { return 0; }
""",
  )

  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [
      p".",
    ],
    objects: [
      p"present.o",
      p"missing.o",
    ],
    lib_objects: [],
    archive_owners: [],
    composites: [],
    unsupported: [],
  )

  cd (root) {
    let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "aarch64-linux-gnu", [], [], [])?
    assert archive_plan.missing_sources.len() == 1
    assert archive_plan.generated_objects.is_empty()
    assert contains_path(archive_plan.missing_sources, "missing.o")
    assert archive_plan.archives.len() == 1
  }
}

test test_kbuild_archive_analysis_preserves_item_order [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-archive-analysis")?
  fp"{root}/first.c".write(
    """int first(void) { return 0; }
""",
  )
  fp"{root}/second.c".write(
    """int second(void) { return 0; }
""",
  )

  cd (root) {
    let results = kbuild.analyze_archive_items(
      [
        {
          object: "first.o",
          owner: ".",
          library: false,
          pi: false,
          composite: "",
          members: [],
          flags: [
            "-DFIRST",
          ],
        },
        {
          object: "second.o",
          owner: "lib",
          library: true,
          pi: false,
          composite: "",
          members: [],
          flags: [
            "-DSECOND",
          ],
        },
      ],
    )?.require(List[ArchiveAnalysisResult])?
    assert results.len() == 2
    assert results[0].object == "first.o"
    assert results[1].object == "second.o"

    let first_tasks = results[0].tasks
    let second_tasks = results[1].tasks
    assert first_tasks[0].source == "first.c"
    assert second_tasks[0].source == "second.c"
    assert first_tasks[0].flags == ["-DFIRST"]
    assert second_tasks[0].flags == ["-DSECOND"]
  }
}

test test_kbuild_parallel_archive_analysis_matches_serial [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-archive-analysis-pool")?
  let cache = test.temp_dir(ctx, name: "linux-analysis-cache")?
  let worker = path.absolute(p"packages/linux/kbuild-archive-analysis-worker.xsh")?
  let xsh_bin = process.which("xsh")?
  fp"{root}/.config".write("CONFIG_JUMP_LABEL=y\n")
  fp"{root}/Kbuild".write("CFLAGS_first.o := -DORIGINAL\n")
  fp"{root}/kernel".mkdir()
  fp"{root}/kernel/jump_label.c".write("int jump_label(void) { return 0; }\n")
  fp"{root}/first.c".write(
    """int first(void) { return 0; }
""",
  )
  fp"{root}/second.c".write(
    """int second(void) { return 0; }
""",
  )

  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [
      p".",
    ],
    objects: [
      p"first.o",
      p"second.o",
      p"kernel/jump_label.o",
    ],
    lib_objects: [],
    archive_owners: [
      {
        object: p"first.o",
        dir: p".",
      },
      {
        object: p"second.o",
        dir: p".",
      },
    ],
    composites: [],
    unsupported: [],
  )

  cd (root) {
    let serial = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "aarch64-linux-gnu", [], [], [])?
    let parallel = test_builtin_archive_plan_with_workers(
      cache,
      plan,
      p"/usr/bin/cc",
      "aarch64-linux-gnu",
      [],
      [],
      [],
      2,
      xsh_bin,
      worker,
    )?
    assert parallel.archives == serial.archives
    assert parallel.link_inputs == serial.link_inputs
    assert parallel.generated_objects == serial.generated_objects
    assert parallel.missing_sources == serial.missing_sources
    assert parallel.tasks.len() == serial.tasks.len()

    for index in range(serial.tasks.len()) {
      assert parallel.tasks[index].name == serial.tasks[index].name
      assert make.argv_text(parallel.tasks[index].argv)? == make.argv_text(serial.tasks[index].argv)?
      assert parallel.tasks[index].deps == serial.tasks[index].deps
    }

    env ({
      XSH_LINUX_KBUILD_ARCHIVE_ONLY: "1",
    }) {
      let compact_serial = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "aarch64-linux-gnu", [], [], [])?
      let compact_parallel = test_builtin_archive_plan_with_workers(
        cache,
        plan,
        p"/usr/bin/cc",
        "aarch64-linux-gnu",
        [],
        [],
        [],
        2,
        xsh_bin,
        worker,
      )?
      assert compact_parallel.archives == compact_serial.archives
      assert compact_parallel.link_inputs == compact_serial.link_inputs
      assert compact_parallel.generated_objects == compact_serial.generated_objects
      assert compact_parallel.missing_sources == compact_serial.missing_sources
      assert compact_parallel.task_count == compact_serial.task_count
      assert compact_parallel.task_specs == compact_serial.task_specs
      assert compact_parallel.tasks.is_empty()
      assert compact_serial.tasks.is_empty()
      assert ! compact_parallel.task_specs.is_empty()
    }
    env ({XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_COMPILE_FLAGS_CACHE_DIR: cache.display(),
      XSH_LINUX_KBUILD_TRUST_COMPILE_FLAGS_CACHE: "0", XSH_LINUX_KBUILD_ARCHIVE_ONLY: "0"}) {
      let prepared = kbuild.prepare_archive_analysis(plan, "aarch64-linux-gnu")?
      p"first.c".remove(missing_ok: false)
      p"Kbuild".write("CFLAGS_first.o := -DCHANGED\n")
      p".config".write("# CONFIG_JUMP_LABEL is not set\n")
      let captured = kbuild.plan_builtin_archives_with_analysis_workers(
        prepared, p"/usr/bin/cc", [], [], [], 2, xsh_bin, worker,
      )?
      let tasks = [task for task in captured.tasks if task.name == ".xsh-kbuild/obj/first.o"]
      assert tasks.len() == 1
      assert "-DORIGINAL" in tasks[0].argv
      assert "-DCHANGED" not in tasks[0].argv
      assert p"first.o" not in captured.missing_sources
      assert [task for task in captured.tasks if task.name == ".xsh-kbuild/obj/kernel/jump_label.o"].len() == 1
    }
  }
}

test test_kbuild_adds_x86_kvm_local_include [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-x86-kvm-include")?
  let cache = test.temp_dir(ctx, name: "linux-kvm-cache")?
  fp"{root}/arch/x86/kvm/mmu".mkdir()

  fp"{root}/arch/x86/kvm/mmu/mmu.c".write(
    """#include "irq.h"
int mmu(void) { return 0; }
""",
  )

  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [
      p"arch/x86/kvm",
    ],
    objects: [
      p"arch/x86/kvm/kvm.o",
    ],
    lib_objects: [],
    archive_owners: [],
    composites: [
      {
        object: p"arch/x86/kvm/kvm.o",
        members: [
          p"arch/x86/kvm/mmu/mmu.o",
        ],
      },
    ],
    unsupported: [],
  )

  cd (root) {
    let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    var saw_mmu = false

    for task in archive_plan.tasks {
      if task.name == ".xsh-kbuild/obj/arch/x86/kvm/mmu/mmu.o" {
        saw_mmu = true
        assert "-I./arch/x86/kvm" in task.argv
      }
    }

    assert saw_mmu
  }
}

test test_kbuild_applies_object_and_subdir_cflags [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-cflags")?
  let cache = test.temp_dir(ctx, name: "linux-cflags-cache")?
  fp"{root}/sound/hda/common".mkdir()
  fp"{root}/sound/hda/controllers".mkdir()
  fp"{root}/.config".write("")

  fp"{root}/sound/hda/common/Makefile".write(
    """CFLAGS_controller.o := -I$(src)
""",
  )

  fp"{root}/sound/hda/controllers/Makefile".write(
    """subdir-ccflags-y += -I$(src)/../common
subdir-ccflags-y += -DDEFAULT_SYMBOL_NAMESPACE='"SOUND"'
ccflags-y := -D'pr_fmt(fmt)=KBUILD_MODNAME ": " fmt'
CFLAGS_intel.o := -I$(src) -DLABEL='"intel"'
""",
  )

  fp"{root}/sound/hda/common/controller.c".write(
    """int controller(void) { return 0; }
""",
  )

  fp"{root}/sound/hda/controllers/intel.c".write(
    """int intel(void) { return 0; }
""",
  )

  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [
      p"sound/hda/common",
      p"sound/hda/controllers",
    ],
    objects: [
      p"sound/hda/common/controller.o",
      p"sound/hda/controllers/intel.o",
    ],
    lib_objects: [],
    archive_owners: [],
    composites: [],
    unsupported: [],
  )

  cd (root) {
    let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    var saw_controller = false
    var saw_intel = false

    for task in archive_plan.tasks {
      if task.name == ".xsh-kbuild/obj/sound/hda/common/controller.o" {
        saw_controller = true
        assert "-I./sound/hda/common" in task.argv
      }

      if task.name == ".xsh-kbuild/obj/sound/hda/controllers/intel.o" {
        saw_intel = true
        assert "-I./sound/hda/controllers" in task.argv
        assert "-I./sound/hda/controllers/../common" in task.argv
        assert "-DDEFAULT_SYMBOL_NAMESPACE=\"SOUND\"" in task.argv
        assert "-Dpr_fmt(fmt)=KBUILD_MODNAME \": \" fmt" in task.argv
        assert "-DLABEL=\"intel\"" in task.argv
      }
    }

    assert saw_controller
    assert saw_intel
  }
}

test test_kbuild_defined_empty_flags_reject_conditional_defaults [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-empty-flags")?
  let cache = test.temp_dir(ctx, name: "linux-empty-flags-cache")?
  fp"{root}/.config".write("")
  fp"{root}/foo.c".write("int foo(void) { return 0; }\n")
  fp"{root}/Kbuild".write("""empty-y :=
empty-y ?= unwanted
ccflags-y :=
ccflags-y ?= -DUNEXPECTED_DIR
subdir-ccflags-y :=
subdir-ccflags-y ?= -DUNEXPECTED_SUBDIR
CFLAGS_foo.o :=
CFLAGS_foo.o ?= -DUNEXPECTED_OBJECT
CFLAGS_foo.o += -DVALUE=$(empty-y)
""")
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p"."], objects: [p"foo.o"], lib_objects: [], archive_owners: [], composites: [], unsupported: [],
  )
  cd (root) {
    let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    let tasks = [task for task in archive_plan.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
    assert tasks.len() == 1
    assert "-DVALUE=" in tasks[0].argv
    assert "-DUNEXPECTED_DIR" not in tasks[0].argv
    assert "-DUNEXPECTED_SUBDIR" not in tasks[0].argv
    assert "-DUNEXPECTED_OBJECT" not in tasks[0].argv
  }
}

test test_kbuild_resolves_compiler_option_calls_in_compile_flags [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-compiler-option-calls")?
  let cache = test.temp_dir(ctx, name: "linux-compiler-option-calls-cache")?
  fp"{root}/.config".write("")
  fp"{root}/foo.c".write("int foo(void) { return 0; }\n")
  fp"{root}/bar.c".write("int bar(void) { return 0; }\n")
  fp"{root}/Kbuild".write("""ccflags-y += $(call cc-disable-warning, unused-but-set-variable)
CFLAGS_foo.o := $(call cc-option,-fxsh-no-such-flag,-DFALLBACK) -DAFTER
CFLAGS_bar.o := $(call cc-disable-warning,xsh-no-such-warning) -DBAR
""")
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p"."], objects: [p"foo.o", p"bar.o"], lib_objects: [], archive_owners: [], composites: [], unsupported: [],
  )
  let clang = if let Ok(found) = process.which("clang") {
    found
  } else {
    test.skip("clang is unavailable to evaluate the compiler option calls")
    return
  }
  cd (root) {
    let archive_plan = test_builtin_archive_plan(cache, plan, clang, "x86_64-linux-gnu", [], [], [])?
    for name in ["foo", "bar"] {
      let tasks = [task for task in archive_plan.tasks if task.name == f".xsh-kbuild/obj/{name}.o"]
      assert tasks.len() == 1
      assert "-Wno-unused-but-set-variable" in tasks[0].argv
      let argv = tasks[0].argv.require(List[Str])?
      assert [arg for arg in argv if "$(" in arg or arg.ends_with(",") or arg.ends_with(")")].is_empty()
    }
    let foo = [task for task in archive_plan.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
    assert "-DFALLBACK" in foo[0].argv
    assert "-DAFTER" in foo[0].argv
    assert "-fxsh-no-such-flag" not in foo[0].argv
    let bar = [task for task in archive_plan.tasks if task.name == ".xsh-kbuild/obj/bar.o"]
    assert "-DBAR" in bar[0].argv
    assert "-Wno-xsh-no-such-warning" not in bar[0].argv
  }
}

test test_kbuild_rejects_unexpanded_compile_arguments [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-unexpanded-flags")?
  let cache = test.temp_dir(ctx, name: "linux-unexpanded-flags-cache")?
  fp"{root}/.config".write("")
  fp"{root}/foo.c".write("int foo(void) { return 0; }\n")
  fp"{root}/Kbuild".write("CFLAGS_foo.o := $(shell echo -DX) -DY\n")
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p"."], objects: [p"foo.o"], lib_objects: [], archive_owners: [], composites: [], unsupported: [],
  )
  cd (root) {
    match test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], []) {
      Ok(_) => test.fail("planning accepted an unexpanded compile argument")
      Err(kbuild.ScriptError.Failed {kind, message}) => {
        assert kind == "kbuild-unexpanded-flag"
        assert "foo.o" in message
        assert "$(shell" in message
      }
      Err(problem) => test.fail(f"unexpected planning error: {problem.message}")
    }
  }
}

test test_kbuild_rebuilds_legacy_compile_flags_cache [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-legacy-flags")?
  let cache = test.temp_dir(ctx, name: "linux-legacy-flags-cache")?
  fp"{root}/.config".write("")
  fp"{root}/foo.c".write("int foo(void) { return 0; }\n")
  fp"{root}/Kbuild".write("CFLAGS_include.o := flags.include\ninclude $(CFLAGS_include.o)\n")
  fp"{root}/flags.include".write("CFLAGS_foo.o := -DVALID\n")
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p"."], objects: [p"foo.o"], lib_objects: [], archive_owners: [], composites: [], unsupported: [],
  )
  cd (root) {
    let _ = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    let local = p".xsh-kbuild-compile-flags.json"
    let stable = fp"{cache}/linux-x86.compile-flags.json"
    for cache_file in [local, stable] {
      let original = cache_file.read_text()?
      let stale = original.replace("-DVALID", with: "-DSTALE").replace("linux-kbuild-compile-flags-v8", with: "linux-kbuild-compile-flags-v7")
      assert stale != original
      cache_file.write(stale)
    }
    let refreshed = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    let tasks = [task for task in refreshed.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
    assert tasks.len() == 1
    assert "-DVALID" in tasks[0].argv
    assert "-DSTALE" not in tasks[0].argv
    assert "linux-kbuild-compile-flags-v8" in local.read_text()?
    for cache_file in [local, stable] {
      cache_file.write(cache_file.read_text()?.replace("-DVALID", with: "-DSTALE"))
    }
    let repaired = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    let repaired_tasks = [task for task in repaired.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
    assert repaired_tasks.len() == 1
    assert "-DVALID" in repaired_tasks[0].argv
    assert "-DSTALE" not in repaired_tasks[0].argv
    p"flags.include".write("CFLAGS_foo.o := -DUPDATED\n")
    let updated = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    let updated_tasks = [task for task in updated.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
    assert updated_tasks.len() == 1
    assert "-DUPDATED" in updated_tasks[0].argv
    assert "-DVALID" not in updated_tasks[0].argv
  }
}

test test_kbuild_compile_flags_cache_binds_parsed_include [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-flags-input-snapshot")?
  let cache = test.temp_dir(ctx, name: "linux-flags-input-cache")?
  fp"{root}/.config".write("")
  fp"{root}/foo.c".write("int foo(void) { return 0; }\n")
  fp"{root}/Kbuild".write("include flags.include\n")
  let included = fp"{root}/flags.include"
  let replacement = fp"{root}/replacement"
  replacement.write("CFLAGS_foo.o := -DNEW\n")
  fs.mkfifo(included, 0o600)
  let command = process.command_argv(
    p"/bin/sh",
    ["/bin/sh", "-c", "exec 3>\"$1\"; printf 'CFLAGS_foo.o := -DOLD\\n' >&3; mv \"$2\" \"$1\"; exec 3>&-", "fixture", included, replacement],
  )
  let writer = spawn command?
  defer writer.cancel(kill_after: 0ms)
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p"."], objects: [p"foo.o"], lib_objects: [], archive_owners: [], composites: [], unsupported: [],
  )
  cd (root) {
    let _ = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    assert (wait writer?).ok
    included.write("CFLAGS_foo.o := -DOLD\n")
    let refreshed = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    let tasks = [task for task in refreshed.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
    assert tasks.len() == 1
    assert "-DOLD" in tasks[0].argv
    assert "-DNEW" not in tasks[0].argv
    included.remove(missing_ok: false)
    fs.mkfifo(included, 0o600)
    replacement.write("CFLAGS_foo.o := -DNEW\n")
    let second_writer = spawn command?
    defer second_writer.cancel(kill_after: 0ms)
    let reused = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    assert (wait second_writer?).ok
    let reused_tasks = [task for task in reused.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
    assert reused_tasks.len() == 1
    assert "-DOLD" in reused_tasks[0].argv
    assert "-DNEW" not in reused_tasks[0].argv
  }
}

test test_kbuild_archive_plan_cache_binds_parsed_compile_flags [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-archive-flags-snapshot")?
  let cache = test.temp_dir(ctx, name: "linux-archive-flags-cache")?
  let recipe = path.absolute(p"packages/linux")?
  fp"{root}/.config".write("")
  fp"{root}/Makefile".write("")
  fp"{root}/foo.c".write("int foo(void) { return 0; }\n")
  fp"{root}/Kbuild".write("include flags.include\n")
  let included = fp"{root}/flags.include"
  let replacement = fp"{root}/replacement"
  replacement.write("CFLAGS_foo.o := -DNEW\n")
  fs.mkfifo(included, 0o600)
  let command = process.command_argv(
    p"/bin/sh",
    ["/bin/sh", "-c", "exec 3>\"$1\"; printf 'CFLAGS_foo.o := -DOLD\\n' >&3; mv \"$2\" \"$1\"; exec 3>&-", "fixture", included, replacement],
  )
  let writer = spawn command?
  defer writer.cancel(kill_after: 0ms)
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p"."], objects: [p"foo.o"], lib_objects: [], archive_owners: [], composites: [], unsupported: [],
  )
  env ({
    XSH_PM_RECIPE_DIR: recipe.display(), XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(),
    XSH_LINUX_KBUILD_COMPILE_FLAGS_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_TRUST_COMPILE_FLAGS_CACHE: "0",
    XSH_LINUX_KBUILD_REUSE_ARCHIVE_PLAN: "1", XSH_LINUX_KBUILD_FORCE_ARCHIVES: "0",
    XSH_LINUX_KBUILD_ARCHIVE_ONLY: "0", XSH_LINUX_KBUILD_STOP_AFTER: "", XSH_LINUX_KBUILD_ONLY: "",
    XSH_LINUX_KBUILD_ARCHIVE_ANALYSIS_JOBS: "1",
  }) {
    cd (root) {
      let first = linux_shared.cached_archive_plan(plan, p"/usr/bin/cc", "x86", "x86_64-linux-gnu", [], [])?
      assert (wait writer?).ok
      let first_tasks = [task for task in first.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
      assert first_tasks.len() == 1
      assert "-DNEW" in first_tasks[0].argv
      included.write("CFLAGS_foo.o := -DOLD\n")
      let refreshed = linux_shared.cached_archive_plan(plan, p"/usr/bin/cc", "x86", "x86_64-linux-gnu", [], [])?
      let tasks = [task for task in refreshed.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
      assert tasks.len() == 1
      assert "-DOLD" in tasks[0].argv
      assert "-DNEW" not in tasks[0].argv
    }
  }?
}

test test_kbuild_archive_plan_cache_invalidates_when_source_appears [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-archive-source-snapshot")?
  let cache = test.temp_dir(ctx, name: "linux-archive-source-cache")?
  let recipe = path.absolute(p"packages/linux")?
  fp"{root}/.config".write("")
  fp"{root}/Makefile".write("")
  fp"{root}/Kbuild".write("obj-y += foo.o\n")
  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p"."], objects: [p"foo.o"], lib_objects: [], archive_owners: [], composites: [], unsupported: [],
  )
  env ({
    XSH_PM_RECIPE_DIR: recipe.display(), XSH_LINUX_KBUILD_PLAN_CACHE_DIR: cache.display(),
    XSH_LINUX_KBUILD_COMPILE_FLAGS_CACHE_DIR: cache.display(), XSH_LINUX_KBUILD_TRUST_COMPILE_FLAGS_CACHE: "0",
    XSH_LINUX_KBUILD_REUSE_ARCHIVE_PLAN: "1", XSH_LINUX_KBUILD_FORCE_ARCHIVES: "0",
    XSH_LINUX_KBUILD_ARCHIVE_ONLY: "0", XSH_LINUX_KBUILD_STOP_AFTER: "", XSH_LINUX_KBUILD_ONLY: "",
    XSH_LINUX_KBUILD_ARCHIVE_ANALYSIS_JOBS: "1",
  }) {
    cd (root) {
      let first = linux_shared.cached_archive_plan(plan, p"/usr/bin/cc", "x86", "x86_64-linux-gnu", [], [])?
      assert p"foo.o" in first.missing_sources
      let epoch = f"c-build-epoch {make.BUILD_EPOCH}"
      for {current_line, stale_line} in [
        {current_line: "linux-archive-plan-cache-v6", stale_line: "linux-archive-plan-cache-v5"},
        {current_line: epoch, stale_line: f"c-build-epoch {make.BUILD_EPOCH - 1}"},
      ] {
        for fingerprint in [p".xsh-kbuild-archive-plan.fingerprint", fp"{cache}/linux-x86.archive-plan.fingerprint"] {
          let current = fingerprint.read_text()?
          let stale = current.replace(current_line, with: stale_line)
          assert stale != current
          fingerprint.write(stale)
        }
        let rebuilt = linux_shared.cached_archive_plan(plan, p"/usr/bin/cc", "x86", "x86_64-linux-gnu", [], [])?
        assert p"foo.o" in rebuilt.missing_sources
        assert current_line in p".xsh-kbuild-archive-plan.fingerprint".read_text()?
      }
      p"foo.c".write("int foo(void) { return 0; }\n")
      let second = linux_shared.cached_archive_plan(plan, p"/usr/bin/cc", "x86", "x86_64-linux-gnu", [], [])?
      assert p"foo.o" not in second.missing_sources
      assert [task for task in second.tasks if task.name == ".xsh-kbuild/obj/foo.o"].len() == 1
      let alternate = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
      let alternate_tasks = [task for task in alternate.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
      assert alternate_tasks.len() == 1
      assert "/usr/bin/false" in alternate_tasks[0].argv
      for report in [p".xsh-kbuild-archive-plan.json", fp"{cache}/linux-x86.archive-plan.json"] {
        let original = report.read_text()?
        let changed = original.replace("/usr/bin/false", with: "/usr/bin/cc")
        assert changed != original
        report.write(changed)
      }
      let repaired = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
      let repaired_tasks = [task for task in repaired.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
      assert repaired_tasks.len() == 1
      assert "/usr/bin/false" in repaired_tasks[0].argv
      let report = p".xsh-kbuild-archive-plan.json"
      let report_text = report.read_text()?
      let original_report = fp"{root}/original-report"
      let changed_report = fp"{root}/changed-report"
      original_report.write(report_text)
      changed_report.write(report_text.replace("/usr/bin/false", with: "/usr/bin/cc"))
      report.remove(missing_ok: false)
      fs.mkfifo(report, 0o600)
      let replace_report = process.command_argv(
        p"/bin/sh",
        ["/bin/sh", "-c", "exec 3>\"$1\"; cat \"$2\" >&3; mv \"$3\" \"$1\"; exec 3>&-", "fixture", report, original_report, changed_report],
      )
      let report_writer = spawn replace_report?
      defer report_writer.cancel(kill_after: 0ms)
      let observed = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
      assert (wait report_writer?).ok
      let observed_tasks = [task for task in observed.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
      assert observed_tasks.len() == 1
      assert "/usr/bin/false" in observed_tasks[0].argv
      let repaired_again = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
      assert repaired_again.task_count == repaired.task_count
      env ({XSH_PM_RECIPE_DIR: fp"{root}/missing-recipe".display()}) {
        let reused = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
        assert reused.task_count == repaired.task_count
      }
      for report_path in [p".xsh-kbuild-archive-plan.json", fp"{cache}/linux-x86.archive-plan.json"] {
        let summary = kbuild.archive_plan_summary_path(report_path)
        let stored = json.read(summary)?.require(ArchiveSummaryReport)?
        json.write(summary, {...stored, task_count: repaired.task_count + 1})
      }
      env ({XSH_LINUX_KBUILD_STOP_AFTER: "plan"}) {
        let repaired_summary = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
        assert repaired_summary.task_count == repaired.task_count
      }
      let reports = [p".xsh-kbuild-archive-plan.json", fp"{cache}/linux-x86.archive-plan.json"]
      for report_path in reports { report_path.chmod(0o000) }
      env ({XSH_LINUX_KBUILD_STOP_AFTER: "plan", XSH_PM_RECIPE_DIR: fp"{root}/missing-recipe".display()}) {
        let summary_only = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
        assert summary_only.task_count == repaired.task_count
      }
      for report_path in reports { report_path.chmod(0o644) }
      let report_texts = [report_path.read_text()? for report_path in reports]
      for report_path in reports { report_path.remove(missing_ok: false) }
      env ({XSH_LINUX_KBUILD_STOP_AFTER: "plan", XSH_PM_RECIPE_DIR: fp"{root}/missing-recipe".display()}) {
        let summary_only = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
        assert summary_only.task_count == repaired.task_count
      }
      for index in range(reports.len()) { reports[index].write(report_texts[index]) }
      p"foo.S".write(".text\n")
      p"foo.c".remove(missing_ok: false)
      let assembly = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
      let assembly_tasks = [task for task in assembly.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
      assert assembly_tasks.len() == 1
      assert "foo.S" in assembly_tasks[0].argv
      p"foo.S".remove(missing_ok: false)
      let missing = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", [], [])?
      assert p"foo.o" in missing.missing_sources
      p"foo.c".write("int foo(void) { return 0; }\n")
      let joined = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", ["-DLEFT\n-DRIGHT"], [])?
      let joined_tasks = [task for task in joined.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
      assert "-DLEFT\n-DRIGHT" in joined_tasks[0].argv
      let split = linux_shared.cached_archive_plan(plan, p"/usr/bin/false", "x86", "x86_64-linux-gnu", ["-DLEFT", "-DRIGHT"], [])?
      let split_tasks = [task for task in split.tasks if task.name == ".xsh-kbuild/obj/foo.o"]
      assert "-DLEFT" in split_tasks[0].argv
      assert "-DRIGHT" in split_tasks[0].argv
      assert "-DLEFT\n-DRIGHT" not in split_tasks[0].argv
    }
  }?
}

test test_kbuild_applies_composite_makefile_cflags_to_subdir_members [fs, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-composite-cflags")?
  let cache = test.temp_dir(ctx, name: "linux-composite-cache")?
  fp"{root}/lib/xor/x86".mkdir()
  fp"{root}/.config".write("")

  fp"{root}/lib/xor/Makefile".write(
    """ccflags-y += -I $(src)
obj-y += xor.o
xor-y += core.o x86/avx.o
CFLAGS_x86/avx.o += -DXOR_MEMBER_FLAG
""",
  )

  fp"{root}/lib/xor/core.c".write("int core(void) { return 0; }\n")
  fp"{root}/lib/xor/x86/avx.c".write("int avx(void) { return 0; }\n")

  let plan: kbuild.KbuildPlan = kbuild.KbuildPlan(
    dirs: [p"lib/xor"],
    objects: [p"lib/xor/xor.o"],
    lib_objects: [],
    archive_owners: [],
    composites: [kbuild.CompositeObject(p"lib/xor/xor.o", [p"lib/xor/core.o", p"lib/xor/x86/avx.o"])],
    unsupported: [],
  )

  cd (root) {
    let archive_plan = test_builtin_archive_plan(cache, plan, p"/usr/bin/cc", "x86_64-linux-gnu", [], [], [])?
    var saw_member = false

    for task in archive_plan.tasks {
      if task.name == ".xsh-kbuild/obj/lib/xor/x86/avx.o" {
        saw_member = true
        assert "./lib/xor" in task.argv
        assert "-DXOR_MEMBER_FLAG" in task.argv
      }
    }

    assert saw_member
  }
}

test test_kbuild_generates_config_headers [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-config-headers")?
  let config = fp"{root}/.config"

  config.write(
    """CONFIG_ALPHA=y
CONFIG_NUMBER=12
CONFIG_TEXT="value"
""",
  )

  kbuild.write_config_headers(config, root, "7.0.5", "arm64")
  let autoconf = fp"{root}/include/generated/autoconf.h".read_text()?
  let auto_conf = fp"{root}/include/config/auto.conf".read_text()?
  assert "#define CONFIG_ALPHA 1" in autoconf
  assert "#define CONFIG_NUMBER 12" in autoconf
  assert "#define CONFIG_TEXT \"value\"" in autoconf
  assert "CONFIG_ALPHA=y" in auto_conf
  assert "CONFIG_NUMBER=12" in auto_conf
}

test test_kbuild_generates_syscall_table [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-syscalls")?
  let table = fp"{root}/syscall.tbl"
  let out = fp"{root}/syscall_table.h"
  let numbers = fp"{root}/unistd.h"

  table.write(
    """0 common read sys_read
2 common open sys_open compat_sys_open
3 64 exit sys_exit - noreturn
4 32 skip32 sys_skip32
""",
  )

  kbuild.generate_syscall_table(table, out, ["common", "64"])

  assert out.read_text()? == """__SYSCALL(0, sys_read)
__SYSCALL(1, sys_ni_syscall)
__SYSCALL_WITH_COMPAT(2, sys_open, compat_sys_open)
__SYSCALL_NORETURN(3, sys_exit)
"""

  kbuild.generate_syscall_numbers(table, numbers, "_ASM_UNISTD_H", "__NR_syscalls", "", ["common", "64"])
  let observed_output_1 = numbers.read_text()?
  assert "#define __NR_read 0" in observed_output_1
  let observed_output_2 = numbers.read_text()?
  assert "#define __NR_exit 3" in observed_output_2
  let observed_output_3 = numbers.read_text()?
  assert "#define __NR_syscalls 4" in observed_output_3
}

test test_kbuild_generates_scsi_devinfo_table [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-scsi-devinfo")?
  fp"{root}/include/scsi".mkdir()
  fp"{root}/include/scsi/scsi_devinfo.h".write("""/* Only scan LUN 0 */
#define BLIST_NOLUN		((__force blist_flags_t)(1ULL << 0))
#define __BLIST_UNUSED_14	((__force blist_flags_t)(1ULL << 14))
#define BLIST_SKIP_IO_HINTS	((__force blist_flags_t)(1ULL << 34))
#define __BLIST_LAST_USED BLIST_SKIP_IO_HINTS
""")

  kbuild.generate_scsi_devinfo_table(root)

  assert fp"{root}/drivers/scsi/scsi_devinfo_tbl.c".read_text()? == """BLIST_FLAG_NAME(NOLUN),
BLIST_FLAG_NAME(SKIP_IO_HINTS),
"""
}

test test_kbuild_generates_offsets_header [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-offsets")?
  let asm_path = fp"{root}/asm-offsets.s"
  let out = fp"{root}/include/generated/asm-offsets.h"

  asm_path.write(
    """.ascii "->FOO 8 offsetof(struct demo, foo)"
.ascii "->"
.ascii "->BAR 16 sizeof(struct demo)"
""",
  )

  kbuild.generate_offsets_header(asm_path, out, "__ASM_OFFSETS_H__")

  assert out.read_text()? == """#ifndef __ASM_OFFSETS_H__
#define __ASM_OFFSETS_H__
/*
 * DO NOT MODIFY.
 *
 * This file was generated by Kbuild
 */

#define FOO 8 /* offsetof(struct demo, foo) */

#define BAR 16 /* sizeof(struct demo) */

#endif
"""
}

test test_kbuild_config_keeps_string_values_that_contain_equals_signs [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-config-strings")?
  fp"{root}/.config".write("""CONFIG_CMDLINE_BOOL=y
CONFIG_CMDLINE="root=PARTLABEL=LAPUTA_ROOT rw console=ttyS0"
""")
  let config = kbuild.load_config(fp"{root}/.config")?
  assert (config.values.get("CMDLINE") ?? "") == "root=PARTLABEL=LAPUTA_ROOT rw console=ttyS0"
  kbuild.write_config_headers(fp"{root}/.config", root, "7.0.5", "x86")
  assert "#define CONFIG_CMDLINE \"root=PARTLABEL=LAPUTA_ROOT rw console=ttyS0\"" in fp"{root}/include/generated/autoconf.h".read_text()?
}

test test_kbuild_x86_vmlinux_archive_leaves_out_efi_stub [error] {
  let inputs = [
    p".xsh-kbuild/obj/lib/cmdline.o",
    p".xsh-kbuild/obj/drivers/firmware/efi/libstub/lib-cmdline.o",
    p".xsh-kbuild/obj/drivers/firmware/efi/efi.o",
  ]
  test.eq(
    kbuild.vmlinux_x86_archive_inputs(inputs),
    [p".xsh-kbuild/obj/lib/cmdline.o", p".xsh-kbuild/obj/drivers/firmware/efi/efi.o"],
  )
}

test test_kbuild_models_final_link_tasks [fs, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "linux-link-tasks")?
  let ar = p"/usr/bin/ar"
  let ld = p"/usr/bin/ld"
  let objcopy = p"/usr/bin/objcopy"
  let built_in = fp"{root}/built-in.a"
  let arch_lib = fp"{root}/arch/arm64/lib/lib.a"
  let efi_lib = fp"{root}/drivers/firmware/efi/libstub/lib.a"
  let vmlinux_a = fp"{root}/vmlinux.a"
  let vmlinux_o = fp"{root}/vmlinux.o"
  let script = fp"{root}/arch/arm64/kernel/vmlinux.lds"
  let export_obj = fp"{root}/.vmlinux.export.o"
  let version_obj = fp"{root}/init/version-timestamp.o"
  let unstripped = fp"{root}/vmlinux.unstripped"
  let vmlinux = fp"{root}/vmlinux"
  let image = fp"{root}/arch/arm64/boot/Image"
  let archive_task = kbuild.vmlinux_archive_task(ar, [built_in, arch_lib], vmlinux_a)
  let expected_archive_argv = ["/usr/bin/ar", "cDPrST", vmlinux_a.display(), built_in.display(), arch_lib.display()]
  assert archive_task.argv.len() == expected_archive_argv.len()
  for index in range(expected_archive_argv.len()) {
    assert archive_task.argv[index] == expected_archive_argv[index]
  }
  let reloc = kbuild.vmlinux_o_task(ld, ["-EL", "-maarch64elf"], vmlinux_a, [efi_lib], vmlinux_o)
  assert "--whole-archive" in reloc.argv
  assert "--start-group" in reloc.argv
  assert efi_lib in reloc.inputs

  let linked = kbuild.vmlinux_unstripped_task(
    ld,
    ["-EL", "-maarch64elf"],
    ["--no-undefined", "-X", "--pic-veneer"],
    script,
    vmlinux_a,
    [efi_lib],
    export_obj,
    version_obj,
    unstripped,
  )

  assert "--script" in linked.argv
  assert version_obj in linked.inputs
  let stripped = kbuild.vmlinux_strip_task(objcopy, unstripped, vmlinux)
  assert "--remove-section=.modinfo" in stripped.argv
  let image_task = kbuild.image_task(objcopy, vmlinux, image)
  assert image_task.argv.get(1)? == "-O"
  assert image_task.argv.get(2)? == "binary"
  let llvm_image_task = kbuild.image_argv_task(["llvm-objcopy"], vmlinux, image)
  assert llvm_image_task.argv.get(0)? == "llvm-objcopy"
  let nonrel_config: kbuild.Kconfig = kbuild.Kconfig(enabled: {}, values: {["RELR"]: "y"})
  let nonrel_flags = kbuild.arm64_vmlinux_ldflags(nonrel_config)
  assert "-shared" in nonrel_flags == false
  assert "--pack-dyn-relocs=relr" in nonrel_flags
  let rel_config: kbuild.Kconfig = kbuild.Kconfig(
    enabled: {},
    values: {["RELOCATABLE"]: "y", ["RELR"]: "y"},
  )
  let rel_flags = kbuild.arm64_vmlinux_ldflags(rel_config)
  assert "-shared" in rel_flags
  assert "--no-apply-dynamic-relocs" in rel_flags
}
