##! ELF runtime-dependency checks applied to package proofs.
use pm.elfdeps

test test_runtime_elf_checks_version_requirements_and_bundled_providers [fs, process, env, error] { |ctx|
  let host = system.uname()?
  guard host.sysname == "Linux" else {
    test.skip("ELF linker fixtures require Linux")
    return
  }
  let cc = process.which("cc")?
  let dir = test.temp_dir(ctx, name: "versions")?
  let provider = dir / "private.so"
  let consumer = dir / "plugin.so"
  let definitions = dir / "provider.c"
  let imports = dir / "consumer.c"
  let script = dir / "versions.map"
  definitions.write("int answer(void) { return 42; }\n")
  imports.write("extern int answer(void); int use_answer(void) { return answer(); }\n")
  for version in ["GLIBCXX_3.4", "GLIBC_2.34"] {
    script.write(version + " { global: answer; };\n")
    run $cc -shared -nostdlib -fPIC "-Wl,-soname,private.so" f"-Wl,--version-script={script}" -o $provider $definitions
    run $cc -shared -nostdlib -fPIC -o $consumer $imports $provider
    for file in [provider, consumer] {
      if version == "GLIBCXX_3.4" {
        let _ = elfdeps.verify_runtime_elf(file, host.machine)?
      } else {
        assert elfdeps.verify_runtime_elf(file, host.machine) is Err(_)
      }
    }
  }
  script.write("GLIBC_2.0 { global: answer; };\n")
  run $cc -shared -nostdlib -fPIC "-Wl,-soname,libgcc_s.so.1" f"-Wl,--version-script={script}" -o $provider $definitions
  run $cc -shared -nostdlib -fPIC -o $consumer $imports $provider
  assert elfdeps.verify_runtime_elf(provider, host.machine) is Err(_)
  let _ = elfdeps.verify_runtime_elf(consumer, host.machine)?
  run $cc -shared -nostdlib -fPIC "-Wl,-soname,libprivate.so" f"-Wl,--version-script={script}" -o $provider $definitions
  run $cc -shared -nostdlib -fPIC -o $consumer $imports $provider
  assert elfdeps.verify_runtime_elf(consumer, host.machine) is Err(_)
  run $cc -shared -nostdlib -fPIC "-Wl,-soname,libc.so.6" -o $provider $definitions
  run $cc -shared -nostdlib -fPIC -o $consumer $imports $provider
  assert elfdeps.verify_runtime_elf(provider, host.machine) is Err(_)
  assert elfdeps.verify_runtime_elf(consumer, host.machine) is Err(_)
}

test test_elfdeps_rejects_a_needed_build_time_path [error] { |_|
  let failures = elfdeps.missing_elf_runtime_dependencies(
    "libva",
    ["musl"],
    ["libc.so", "../../build-root/usr/lib/libdl.so"],
    "",
    {"libc.so": "musl"},
  )

  assert failures.len() == 1
  assert failures[0].soname == "../../build-root/usr/lib/libdl.so"
  assert failures[0].gap == .BuildTimePath
}

test test_elfdeps_accepts_names_its_dependencies_provide [error] { |_|
  let failures = elfdeps.missing_elf_runtime_dependencies(
    "ghostty-custom",
    ["musl", "mesa"],
    ["libc.so", "libEGL.so.1"],
    "",
    {"libc.so": "musl", "libEGL.so.1": "mesa"},
  )

  assert failures == []
}

test test_elfdeps_rejects_a_name_no_installed_package_provides [error] { |_|
  let failures = elfdeps.missing_elf_runtime_dependencies(
    "play",
    ["musl"],
    ["libc.musl-x86_64.so.1", "libvulkan.so.1"],
    "/lib/ld-musl-x86_64.so.1",
    {"libc.so": "musl"},
  )

  assert failures.len() == 1
  assert failures[0].soname == "libvulkan.so.1"
  assert failures[0].gap == .Unprovided
}

test test_elfdeps_rejects_a_provider_outside_the_dependency_closure [error] { |_|
  let failures = elfdeps.missing_elf_runtime_dependencies(
    "play",
    ["musl"],
    ["libc.so", "libasound.so.2"],
    "",
    {"libc.so": "musl", "libasound.so.2": "alsa-lib"},
  )

  assert failures.len() == 1
  assert failures[0].gap == elfdeps.Undeclared("alsa-lib")
}

test test_elfdeps_resolves_musl_loader_names_to_musl [error] { |_|
  let needed = ["libc.musl-x86_64.so.1", "libm.so.6", "libpthread.so.0", "libdl.so.2"]
  let accepted = elfdeps.missing_elf_runtime_dependencies("play", ["musl"], needed, "/lib/ld-musl-x86_64.so.1", {})
  assert accepted == []

  let undeclared = elfdeps.missing_elf_runtime_dependencies("play", [], needed, "/lib/ld-musl-x86_64.so.1", {})
  assert undeclared.len() == 1
  assert undeclared[0].gap == elfdeps.Undeclared("musl")

  let alias_without_musl = elfdeps.missing_elf_runtime_dependencies("play", [], ["libm.so.6"], "", {"libm.so.6": "other"})
  assert alias_without_musl.len() == 1
  assert alias_without_musl[0].gap == elfdeps.Undeclared("musl")

  let lookalike = elfdeps.missing_elf_runtime_dependencies("play", ["musl"], ["libcap.so.2"], "", {})
  assert lookalike.len() == 1
  assert lookalike[0].gap == .Unprovided
}

test test_a_shared_crabc_program_takes_only_its_libc_from_its_interpreter [error] { |_|
  let loader = "/lib/ld-crabc-x86_64.so.1"
  assert elfdeps.missing_elf_runtime_dependencies("tinyland", ["crabc-runtime"], ["libc.so"], loader, {}) == []

  let undeclared = elfdeps.missing_elf_runtime_dependencies("tinyland", ["musl"], ["libc.so"], loader, {})
  assert [failure.gap for failure in undeclared] == [elfdeps.Undeclared("crabc-runtime")]

  let musl_name = elfdeps.missing_elf_runtime_dependencies("tinyland", ["crabc-runtime", "musl"], ["libc.so", "libm.so.6"], loader, {})
  assert [failure.gap for failure in musl_name] == [elfdeps.Unprovided]
  assert musl_name[0].soname == "libm.so.6"
}

test test_elfdeps_resolves_loader_filenames_and_runpath [fs, process, env, error] { |ctx|
  guard system.uname()?.sysname == "Linux" else {
    test.skip("ELF linker fixtures require Linux")
    return
  }
  let root = test.temp_dir(ctx, name: "elfdeps-loader")?
  let db = fp"{root}/var/lib/xsh-pm/packages/provider"
  db.mkdir(true)
  fp"{root}/usr/lib".mkdir(true)
  fp"{root}/opt/private".mkdir(true)
  fp"{root}/usr/bin".mkdir(true)
  let cc = process.which("cc")?
  let source = fp"{root}/library.c"
  source.write("int answer(void) { return 42; }\n")
  let library = fp"{root}/opt/private/real.so"
  let consumer = fp"{root}/usr/bin/consumer"
  let consumer_rpath = fp"{root}/usr/bin/consumer-rpath"
  run $cc "-shared" "-nostdlib" "-fPIC" "-Wl,-soname,libanswer.so.1" "-o" $library $source
  fp"{root}/opt/private/libanswer.so.1".symlink(to: p"real.so")
  let consumer_source = fp"{root}/consumer.c"
  consumer_source.write("extern int answer(void); int result(void) { return answer(); }\n")
  run $cc "-shared" "-nostdlib" "-fPIC" "-o" $consumer $consumer_source $library
  run $cc "-shared" "-nostdlib" "-fPIC" r"-Wl,-rpath,$ORIGIN/../../opt/private" "-o" $consumer_rpath $consumer_source $library
  fp"{db}/manifest.json".write("[\"opt/private/real.so\",\"opt/private/libanswer.so.1\"]")
  let providers = elfdeps.collect_installed_path_owners(root)?
  let plain = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer", fp"{root}/usr/bin/consumer", root, providers)?
  assert plain.len() == 1
  assert plain[0].gap == .Unprovided
  fp"{root}/etc".mkdir(true)
  let machine = system.uname()?.machine
  let config = fp"{root}/etc/ld-musl-{machine}.path"
  config.write("/opt/private\n")
  let configured = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer", fp"{root}/usr/bin/consumer", root, providers)?
  assert configured == []
  config.remove()
  let with_path = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer-rpath", fp"{root}/usr/bin/consumer-rpath", root, providers)?
  assert with_path == []
  fp"{root}/opt/private/libanswer.so.1".remove()
  let without_link = elfdeps.collect_installed_path_owners(root)?
  let soname_only = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer-rpath", fp"{root}/usr/bin/consumer-rpath", root, without_link)?
  assert soname_only.len() == 1
  assert soname_only[0].gap == .Unprovided
  fp"{root}/opt/private/libanswer.so.1".symlink(to: p"real.so")
  if system.uname()?.machine == "x86_64" {
    let fallback = fp"{root}/usr/lib/libanswer.so.1"
    library.copy(to: fallback)
    fp"{db}/manifest.json".write("[\"opt/private/real.so\",\"opt/private/libanswer.so.1\",\"usr/lib/libanswer.so.1\"]")
    let wrong_arch = fp"{root}/opt/private/wrong.so"
    run $cc "-m32" "-shared" "-nostdlib" "-fPIC" "-o" $wrong_arch $source
    fp"{root}/opt/private/libanswer.so.1".remove()
    fp"{root}/opt/private/libanswer.so.1".symlink(to: p"wrong.so")
    let wrong_providers = elfdeps.collect_installed_path_owners(root)?
    let wrong = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer-rpath", fp"{root}/usr/bin/consumer-rpath", root, wrong_providers)?
    assert wrong.len() == 1
    assert wrong[0].gap == .Unprovided
    wrong_arch.write(library.read_bytes()?)
    let _ = bytes.write_at(wrong_arch, 56, bytes.from_ints([0, 0])?)?
    let no_segments = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer-rpath", fp"{root}/usr/bin/consumer-rpath", root, wrong_providers)?
    assert no_segments.len() == 1
    assert no_segments[0].gap == .Unprovided
    let image = library.read_bytes()?
    wrong_arch.write(image)
    let program_offset = bytes.unpack_le(image, 8, offset: 32)?
    let program_size = bytes.unpack_le(image, 2, offset: 54)?
    let program_count = bytes.unpack_le(image, 2, offset: 56)?
    for index in range(program_count) {
      let offset = program_offset + index * program_size
      if bytes.unpack_le(image, 4, offset:)? == 2 {
        let address = bytes.unpack_le(image, 8, offset: offset + 16)?
        let _ = bytes.write_at(wrong_arch, offset + 16, bytes.pack_le(address + 1, 8)?)?
      }
    }
    let mismapped = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer-rpath", fp"{root}/usr/bin/consumer-rpath", root, wrong_providers)?
    assert mismapped.len() == 1
    assert mismapped[0].gap == .Unprovided
    wrong_arch.write(library.read_bytes()?.slice(0, 64))
    let truncated = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer-rpath", fp"{root}/usr/bin/consumer-rpath", root, wrong_providers)?
    assert truncated.len() == 1
    assert truncated[0].gap == .Unprovided
    wrong_arch.write("not an ELF image")
    let text = elfdeps.installed_file_elf_dependency_failures("consumer", {provider: true}, p"usr/bin/consumer-rpath", fp"{root}/usr/bin/consumer-rpath", root, wrong_providers)?
    assert text.len() == 1
    assert text[0].gap == .Unprovided
    fp"{root}/opt/private/libanswer.so.1".remove()
    fp"{root}/opt/private/libanswer.so.1".symlink(to: p"real.so")
  }
  let undeclared = elfdeps.installed_file_elf_dependency_failures("consumer", {}, p"usr/bin/consumer-rpath", fp"{root}/usr/bin/consumer-rpath", root, providers)?
  assert undeclared.len() == 1
  assert undeclared[0].gap == .Undeclared("provider")
}

test test_elfdeps_inherits_search_path_for_private_dependency_chain [fs, process, env, error] { |ctx|
  guard system.uname()?.sysname == "Linux" else {
    test.skip("ELF linker fixtures require Linux")
    return
  }
  let root = test.temp_dir(ctx, name: "elfdeps-private-chain")?
  let db = fp"{root}/var/lib/xsh-pm/packages/app"
  db.mkdir(true)
  fp"{root}/usr/bin".mkdir(true)
  fp"{root}/usr/lib/private".mkdir(true)
  let leaf_source = fp"{root}/leaf.c"
  let middle_source = fp"{root}/middle.c"
  let app_source = fp"{root}/app.c"
  let leaf = fp"{root}/usr/lib/private/libleaf.so.1"
  let middle = fp"{root}/usr/lib/private/libmiddle.so.1"
  let app = fp"{root}/usr/bin/app"
  leaf_source.write("int leaf(void) { return 42; }\n")
  middle_source.write("extern int leaf(void); int middle(void) { return leaf(); }\n")
  app_source.write("extern int middle(void); void _start(void) { middle(); }\n")
  let cc = process.which("cc")?
  run $cc "-nostdlib" "-shared" "-fPIC" "-Wl,-soname,libleaf.so.1" "-o" $leaf $leaf_source
  run $cc "-nostdlib" "-shared" "-fPIC" "-Wl,-soname,libmiddle.so.1" "-o" $middle $middle_source $leaf
  run $cc "-nostdlib" r"-Wl,-rpath,$ORIGIN/../lib/private" "-Wl,--allow-shlib-undefined" "-o" $app $app_source $middle
  let manifest = [p"usr/bin/app", p"usr/lib/private/libmiddle.so.1", p"usr/lib/private/libleaf.so.1"]
  fp"{db}/manifest.json".write("[\"usr/bin/app\",\"usr/lib/private/libmiddle.so.1\",\"usr/lib/private/libleaf.so.1\"]")
  let providers = elfdeps.collect_installed_path_owners(root)?
  assert elfdeps.package_elf_dependency_failures(root, "app", {musl: true}, manifest, providers)? == []
  leaf.remove()
  let missing = elfdeps.package_elf_dependency_failures(root, "app", {musl: true}, manifest, providers)?
  assert missing.len() == 1
  assert missing[0].soname == "libleaf.so.1"
  assert missing[0].gap == .Unprovided
}

test test_elfdeps_propagates_path_lookup_errors [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "elfdeps-lookup-error")?
  let db = fp"{root}/var/lib/xsh-pm/packages/provider"
  db.mkdir(true)
  fp"{root}/blocked".write("not a directory")
  fp"{db}/manifest.json".write("[\"blocked/libexample.so\"]")
  assert elfdeps.collect_installed_path_owners(root) is Err(_)
}

test test_elfdeps_requires_every_symlink_and_target_owner [fs, process, env, error] { |ctx|
  guard system.uname()?.sysname == "Linux" else {
    test.skip("ELF linker fixtures require Linux")
    return
  }
  let root = test.temp_dir(ctx, name: "elfdeps-owners")?
  let db = fp"{root}/var/lib/xsh-pm/packages"
  fp"{db}/target".mkdir(true)
  fp"{db}/link".mkdir(true)
  fp"{db}/directory".mkdir(true)
  fp"{root}/opt/lib".mkdir(true)
  fp"{root}/usr/bin".mkdir(true)
  let source = fp"{root}/library.c"
  let consumer_source = fp"{root}/consumer.c"
  let library = fp"{root}/opt/lib/real.so"
  let consumer = fp"{root}/usr/bin/consumer"
  source.write("int answer(void) { return 42; }\n")
  consumer_source.write("extern int answer(void); int result(void) { return answer(); }\n")
  let cc = process.which("cc")?
  run $cc "-shared" "-nostdlib" "-fPIC" "-Wl,-soname,libanswer.so.1" "-o" $library $source
  run $cc "-shared" "-nostdlib" "-fPIC" "-Wl,-rpath,/usr/lib-link/../lib" "-o" $consumer $consumer_source $library
  fp"{root}/opt/lib/libanswer.so.1".symlink(to: p"real.so")
  fp"{root}/usr/lib-link".symlink(to: p"../opt/lib")
  fp"{db}/target/manifest.json".write("[\"opt/lib/real.so\"]")
  fp"{db}/link/manifest.json".write("[\"opt/lib/libanswer.so.1\"]")
  fp"{db}/directory/manifest.json".write("[\"usr/lib-link\"]")
  let providers = elfdeps.collect_installed_path_owners(root)?
  let all = elfdeps.installed_file_elf_dependency_failures("consumer", {target: true, link: true, directory: true}, p"usr/bin/consumer", consumer, root, providers)?
  assert all == []
  let missing_target = elfdeps.installed_file_elf_dependency_failures("consumer", {link: true, directory: true}, p"usr/bin/consumer", consumer, root, providers)?
  assert missing_target.len() == 1
  assert missing_target[0].gap == .Undeclared("target")
  let missing_link = elfdeps.installed_file_elf_dependency_failures("consumer", {target: true, directory: true}, p"usr/bin/consumer", consumer, root, providers)?
  assert missing_link.len() == 1
  assert missing_link[0].gap == .Undeclared("link")
  let missing_directory = elfdeps.installed_file_elf_dependency_failures("consumer", {target: true, link: true}, p"usr/bin/consumer", consumer, root, providers)?
  assert missing_directory.len() == 1
  assert missing_directory[0].gap == .Undeclared("directory")
  let alternate = fp"{root}/usr/bin/alternate"
  run $cc "-shared" "-nostdlib" "-fPIC" "-Wl,-rpath,/usr/lib-link/../lib:/opt/lib" "-o" $alternate $consumer_source $library
  let equivalent = elfdeps.installed_file_elf_dependency_failures("consumer", {target: true, link: true}, p"usr/bin/alternate", alternate, root, providers)?
  assert equivalent == []
  let no_link = elfdeps.installed_file_elf_dependency_failures("consumer", {target: true}, p"usr/bin/alternate", alternate, root, providers)?
  assert no_link.len() == 2
  fp"{root}/opt/other".mkdir()
  library.copy(to: fp"{root}/opt/other/real.so")
  fp"{root}/opt/other/libanswer.so.1".symlink(to: p"real.so")
  fp"{db}/target/manifest.json".write("[\"opt/lib/real.so\",\"opt/other/real.so\"]")
  fp"{db}/link/manifest.json".write("[\"opt/lib/libanswer.so.1\",\"opt/other/libanswer.so.1\"]")
  let different = fp"{root}/usr/bin/different"
  run $cc "-shared" "-nostdlib" "-fPIC" "-Wl,-rpath,/usr/lib-link/../lib:/opt/other" "-o" $different $consumer_source $library
  let updated = elfdeps.collect_installed_path_owners(root)?
  let shadowed = elfdeps.installed_file_elf_dependency_failures("consumer", {target: true, link: true}, p"usr/bin/different", different, root, updated)?
  assert shadowed.len() == 1
  assert shadowed[0].gap == .Undeclared("directory")
}

test test_elfdeps_checks_shared_diamond_once_per_executable [fs, process, env, error] { |ctx|
  guard system.uname()?.sysname == "Linux" else {
    test.skip("ELF linker fixtures require Linux")
    return
  }
  let root = test.temp_dir(ctx, name: "elfdeps-diamond")?
  let db = fp"{root}/var/lib/xsh-pm/packages/app"
  db.mkdir(true)
  fp"{root}/usr/bin".mkdir(true)
  fp"{root}/usr/lib".mkdir(true)
  let cc = process.which("cc")?
  let leaf_source = fp"{root}/leaf.c"
  let common_source = fp"{root}/common.c"
  let left_source = fp"{root}/left.c"
  let right_source = fp"{root}/right.c"
  let app_source = fp"{root}/app.c"
  leaf_source.write("int leaf(void) { return 1; }\n")
  common_source.write("extern int leaf(void); int common(void) { return leaf(); }\n")
  left_source.write("extern int common(void); int left(void) { return common(); }\n")
  right_source.write("extern int common(void); int right(void) { return common(); }\n")
  app_source.write("extern int left(void), right(void); void _start(void) { left(); right(); }\n")
  let leaf = fp"{root}/usr/lib/libleaf.so"
  let common = fp"{root}/usr/lib/libcommon.so"
  let left = fp"{root}/usr/lib/libleft.so"
  let right = fp"{root}/usr/lib/libright.so"
  let app = fp"{root}/usr/bin/app"
  run $cc "-nostdlib" "-shared" "-fPIC" "-Wl,-soname,libleaf.so" "-o" $leaf $leaf_source
  run $cc "-nostdlib" "-shared" "-fPIC" "-Wl,-soname,libcommon.so" "-o" $common $common_source $leaf
  run $cc "-nostdlib" "-shared" "-fPIC" "-Wl,-soname,libleft.so" "-o" $left $left_source $common
  run $cc "-nostdlib" "-shared" "-fPIC" "-Wl,-soname,libright.so" "-o" $right $right_source $common
  run $cc "-nostdlib" "-Wl,--allow-shlib-undefined" "-o" $app $app_source $left $right
  let manifest = [p"usr/bin/app", p"usr/lib/libleaf.so", p"usr/lib/libcommon.so", p"usr/lib/libleft.so", p"usr/lib/libright.so"]
  fp"{db}/manifest.json".write("[\"usr/bin/app\",\"usr/lib/libleaf.so\",\"usr/lib/libcommon.so\",\"usr/lib/libleft.so\",\"usr/lib/libright.so\"]")
  let providers = elfdeps.collect_installed_path_owners(root)?
  leaf.remove()
  let failures = elfdeps.package_elf_dependency_failures(root, "app", {musl: true}, manifest, providers)?
  assert failures.len() == 1
  assert failures[0].soname == "libleaf.so"
  assert failures[0].gap == .Unprovided
}
