##! Mesa's pinned, build-only LLVM input and JIT target selection.
use packages.llvm-toolchain.PKGBUILD as toolchain
use packages.mesa.PKGBUILD as mesa
use packages.upstream_pins

const misc_path = "src/gallium/auxiliary/gallivm/lp_bld_misc.cpp"
const orc_path = "src/gallium/auxiliary/gallivm/lp_bld_init_orc.cpp"

test mesa_uses_the_matching_development_release [fs, error] {
  let source = upstream_pins.llvm_prebuilt_dev_source
  let url = source.source.display()
  assert "llvm-musl-VERSION-dc0d9b9/" in toolchain.upstream_sources[0].source.display()
  assert f"llvm-musl-{toolchain.ver}-dc0d9b9/" in url
  assert f"clang+llvm-{toolchain.ver}-ARCH-linux-musl-dev.tar.xz" in url
  assert source in mesa.upstream_sources
  assert "llvm-toolchain" in mesa.mkdeps_host
  assert "llvm-static" not in mesa.mkdeps_host
  assert "zlib" not in mesa.deps and "zlib" not in mesa.mkdeps_host
  assert source.checksums.len() == 2
  assert source.checksums[0].arch == "aarch64"
  assert source.checksums[0].sha256 == "cf6e217a470dbe7b0b19ac10fccb8859ee29db8685a04bb1489ee04efa4b1d62"
  assert source.checksums[1].arch == "x86_64"
  assert source.checksums[1].sha256 == "cbc92a14a2bbb6c0e52bb6efc1fd1b23000351e40336afb2ceac53df7e45c3f6"
}

test rejects_dynamic_llvm_cxx_and_zlib {
  for name in ["libLLVM.so.23", "libLLVM-23.so", "libc++.so.1", "libc++abi.so.1", "libz.so", "libz.so.1"] {
    assert mesa.mesa_forbidden_library(name), name
  }
  for name in ["libdrm.so.2", "libzstd.so.1", "libc.so"] {
    assert ! mesa.mesa_forbidden_library(name), name
  }
}

test gallivm_jits_use_the_target_triple [fs, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "mesa jit triple")?
  let dir = fp"{root}/src/gallium/auxiliary/gallivm"
  dir.mkdir()
  let misc = fp"{root}/{misc_path}"
  let orc = fp"{root}/{orc_path}"
  for triple in ["x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"] {
    misc.write("   EngineBuilder builder(std::unique_ptr<Module>(unwrap(M)));")
    orc.write("   JITTargetMachineBuilder JTMB((Triple(sys::getProcessTriple())));")
    cd (root) { mesa.mesa_patch_jit_triple(triple)? }
    assert f"LLVMSetTarget(M, \"{triple}\");" in misc.read_text()?
    assert f"Triple(\"{triple}\")" in orc.read_text()?
    assert "#else" in orc.read_text()?
    assert "Triple(sys::getProcessTriple())" in orc.read_text()?
  }
  misc.write("upstream changed")
  cd (root) {
    assert mesa.mesa_patch_jit_triple("x86_64-unknown-linux-musl") is Err(_)
  }
}
