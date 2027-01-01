use qualification.llvm.inputs as inputs

const recipe = """
  "-DLLVM_ENABLE_ZLIB=OFF",
  "-DLLVM_ENABLE_RTTI=OFF",
  """

const cache = """
  set(LLVM_TARGETS_TO_BUILD "X86;AArch64" CACHE STRING "")
  set(LLVM_ENABLE_ZLIB ON CACHE BOOL "")
  set(LLVM_ENABLE_RTTI OFF CACHE BOOL "")
  """

test llvm_explicit_inputs_match_and_differ {
  assert inputs.llvm_cache_value(cache, "LLVM_TARGETS_TO_BUILD")? == "X86;AArch64"
  let rtti = inputs.llvm_flag_comparison(recipe, cache, "LLVM_ENABLE_RTTI")?
  assert rtti.equal
  assert rtti.mesa_static == "OFF"
  let zlib = inputs.llvm_flag_comparison(recipe, cache, "LLVM_ENABLE_ZLIB")?
  assert ! zlib.equal
  assert zlib.producer == "ON"
  assert zlib.mesa_static == "OFF"
  let changed = cache.replace("set(LLVM_ENABLE_ZLIB ON", with: "set(LLVM_ENABLE_ZLIB OFF")
  assert inputs.llvm_flag_comparison(recipe, changed, "LLVM_ENABLE_ZLIB")?.equal
}

test llvm_ambiguous_missing_and_unsupported_inputs_fail_closed {
  assert inputs.llvm_cache_value(cache, "LLVM_ENABLE_PIC") is Err(_)
  assert inputs.llvm_recipe_value(recipe, "LLVM_ENABLE_ZSTD") is Err(_)
  assert inputs.llvm_cache_value(cache + cache, "LLVM_ENABLE_ZLIB") is Err(_)
  assert inputs.llvm_recipe_value(recipe + "\n" + recipe, "LLVM_ENABLE_ZLIB") is Err(_)
  assert inputs.llvm_cache_value("set(LLVM_ENABLE_ZLIB ON)", "LLVM_ENABLE_ZLIB") is Err(_)
  assert inputs.llvm_cache_value("set(LLVM_ENABLE_ZLIB ON CACHE BOOL", "LLVM_ENABLE_ZLIB") is Err(_)
  assert inputs.llvm_recipe_value("\"-DLLVM_ENABLE_ZLIB=ON\"", "LLVM_ENABLE_ZLIB") is Err(_)
  assert inputs.llvm_require_line("build\ninstall\n", "install")? == "install"
  assert inputs.llvm_require_line("build\n", "install") is Err(_)
  assert inputs.llvm_require_line("install\ninstall\n", "install") is Err(_)
}
