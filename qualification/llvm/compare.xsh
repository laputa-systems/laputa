##! Compare pinned LLVM producer inputs with Laputa's Mesa static LLVM recipe.
##! Run from the Laputa worktree: xsh qualification/llvm/compare.xsh -- PRODUCER_REPOSITORY
##! Reads Git objects only. The report is input evidence, not a substitution verdict.
use qualification.llvm.inputs as inputs

type LockedInput = {name: Str, version: Str, sha256: Str}
type SourceLock = {inputs: List[LockedInput]}
type EvidenceEdge = {from: Str, to: Str, relation: Str, source_line: Str}

const laputa_rev = "2eb52f27f50355706a64640e84791835e6fd2e91"
const pinned_rev = "dc0d9b96ab4c5ddb11e308303e0129a559f2235d"
const current_rev = "de729852d0be4dc2acedf91155a57ea700bed2e9"

proc source(repo: Path, revision: Str, file: Str) -> Result[Str] {
  run.text git "-C" $repo "show" f"{revision}:{file}"
}

proc llvm_observe(repo: Path, revision: Str) {
  let cache = source(repo, revision, "cmake/llvm-musl-distribution.cmake")?
  let script = source(repo, revision, "scripts/build.sh")?
  let flags = ["CMAKE_BUILD_TYPE", "LLVM_ENABLE_ZLIB", "LLVM_ENABLE_ZSTD", "LLVM_ENABLE_LIBXML2", "LLVM_ENABLE_RTTI", "LLVM_ENABLE_EH", "ZLIB_USE_STATIC_LIBS"]
  let facts = [{key, value: inputs.llvm_cache_value(cache, key)?} for key in flags]
  let archives = inputs.llvm_require_line(script, "cmake --build \"$BUILD2\" --target llvm-libraries llvm-config")?
  let install = inputs.llvm_require_line(script, "cmake --build \"$BUILD2\" --target install-llvm-libraries install-llvm-headers install-llvm-config install-cmake-exports")?
  let split = inputs.llvm_require_line(script, r"""LC_ALL=C comm -13 "${STATE}/base.files" "${STATE}/all.files" > "${STATE}/dev.files""" + "\"")?
  let patch = inputs.llvm_require_line(script, r""""${REPO}/scripts/apply-patches.sh" "$SRC""" + "\"")?
  let stage1_cc = inputs.llvm_require_line(script, "-DCMAKE_C_COMPILER=clang")?
  let stage2_cc = inputs.llvm_require_line(script, r"""-DCMAKE_C_COMPILER="${STAGE1}/bin/clang""" + "\"")?
  let stage2_cxx = inputs.llvm_require_line(script, r"""-DCMAKE_CXX_COMPILER="${STAGE1}/bin/clang++""" + "\"")?
  let stage2_libcxx = inputs.llvm_require_line(script, "-DLLVM_ENABLE_LIBCXX=ON")?
  let native_host = inputs.llvm_input_line(script, "[ \"$(uname -m)\" = \"$LLVM_ARCH\" ]")?
  {revision: revision, targets: inputs.llvm_cache_value(cache, "LLVM_TARGETS_TO_BUILD")?, flags: facts, archives: archives, install: install, split: split, patch: patch, stage1_cc: stage1_cc, stage2_cc: stage2_cc, stage2_cxx: stage2_cxx, stage2_libcxx: stage2_libcxx, native_host: native_host}
}

cli main(producer: Path) {
  let root = p"."
  let recipe = source(root, laputa_rev, "packages/llvm-static/PKGBUILD.xsh")?
  let toolchain = source(root, laputa_rev, "packages/llvm-toolchain/PKGBUILD.xsh")?
  let mesa = source(root, laputa_rev, "packages/mesa/PKGBUILD.xsh")?
  let pinned_cache = source(producer, pinned_rev, "cmake/llvm-musl-distribution.cmake")?
  let old_env = source(producer, pinned_rev, "llvm-source.env")?
  let new_lock = source(producer, current_rev, "sources.lock.json")?
  let lock = json.decode(new_lock)?.require(SourceLock)?
  let llvm = [item for item in lock.inputs if item.name == "llvm-project"]
  if llvm.len() != 1 {
    eprint "expected exactly one llvm-project in current producer lock"
    exit 1
  }
  let version_line = inputs.llvm_input_line(recipe, "export const ver = ")?
  let checksum_line = inputs.llvm_input_line(recipe, "sha256: ")?
  let consumer_version = version_line.split("\"")[1]
  let consumer_sha = checksum_line.split("\"")[1]
  let producer_version = inputs.llvm_input_line(old_env, "LLVM_VERSION=")?.split("=")[1]
  let producer_sha = inputs.llvm_input_line(old_env, "LLVM_SOURCE_SHA256=")?.split("=")[1]
  let release = inputs.llvm_input_line(toolchain, "source: p\"https://github.com/laputa-systems/llvm-prebuilt-musl/releases/")?
  if "-dc0d9b9/" not in release {
    eprint "Laputa toolchain source does not name the pinned producer"
    exit 1
  }
  let target_x86 = inputs.llvm_require_line(recipe, "\"x86_64\" => Ok(\"X86\"),")?
  let target_arm = inputs.llvm_require_line(recipe, "\"aarch64\" => Ok(\"AArch64\"),")?
  let target_option = inputs.llvm_require_line(recipe, "f\"-DLLVM_TARGETS_TO_BUILD={target}\",")?
  let build = inputs.llvm_require_line(recipe, "run $ninja \"-C\" \"build\" $jobs_flag \"llvm-libraries\" \"llvm-headers\" \"llvm-config\"")?
  let install = inputs.llvm_require_line(recipe, "run $ninja \"-C\" \"build\" \"install-llvm-libraries\" \"install-llvm-headers\"")?
  let mesa_llvm = inputs.llvm_require_line(mesa, "\"-Dllvm=enabled\",")?
  let mesa_static = inputs.llvm_require_line(mesa, "\"-Dshared-llvm=disabled\",")?
  let mesa_dep = inputs.llvm_require_line(mesa, "\"llvm-static\",")?
  let mesa_path = inputs.llvm_input_line(mesa, "PATH: f\"")?
  let keys = ["LLVM_ENABLE_ZLIB", "LLVM_ENABLE_ZSTD", "LLVM_ENABLE_LIBXML2", "LLVM_ENABLE_RTTI"]
  let comparison = [inputs.llvm_flag_comparison(recipe, pinned_cache, key)? for key in keys]
  let current_cache = source(producer, current_rev, "cmake/llvm-musl-distribution.cmake")?
  let current_comparison = [inputs.llvm_flag_comparison(recipe, current_cache, key)? for key in keys]
  let pinned = llvm_observe(producer, pinned_rev)?
  let current = llvm_observe(producer, current_rev)?
  let current_script = source(producer, current_rev, "scripts/build.sh")?
  let cpu_x86 = inputs.llvm_input_line(current_script, "x86_64) CPU_FLAGS=")?
  let cpu_arm = inputs.llvm_input_line(current_script, "*) CPU_FLAGS=")?
  let pic = inputs.llvm_recipe_value(recipe, "LLVM_ENABLE_PIC")?
  let edges: List[EvidenceEdge] = [
    {from: "producer stage-1 clang", to: "stage-2 compiler", relation: "configured input", source_line: pinned.stage2_cxx},
    {from: "stage-2 llvm-libraries", to: "producer development install", relation: "build then install", source_line: pinned.install},
    {from: "producer development install", to: "development manifest", relation: "difference from base install", source_line: pinned.split},
    {from: "Laputa llvm-static", to: "Mesa", relation: "host build dependency", source_line: mesa_dep},
  ]
  let report = {
    laputa_revision: laputa_rev,
    qualification: "unproven: source observations only; successful execution is not a compatibility gate",
    source_identity: {consumer_version: consumer_version, consumer_sha256: consumer_sha, pinned_version: producer_version, pinned_sha256: producer_sha, current_version: llvm[0].version, current_sha256: llvm[0].sha256, pinned_equal: consumer_version == producer_version and consumer_sha == producer_sha, current_equal: consumer_version == llvm[0].version and consumer_sha == llvm[0].sha256},
    release_line: release,
    consumer: {target_x86: target_x86, target_arm: target_arm, target_option: target_option, build: build, install: install, mesa_llvm: mesa_llvm, mesa_static: mesa_static, mesa_config_path: mesa_path},
    pinned: pinned,
    current: current,
    current_cpu_flags: [cpu_x86, cpu_arm],
    consumer_explicit_pic: pic,
    explicit_flag_comparison: comparison,
    current_explicit_flag_comparison: current_comparison,
    evidence_edges: edges,
    limitations: [
      "Source archive identity is not patched source identity: inspect both patch inventories and Laputa recipe patches.",
      "Stage 2 installs the development files separately; the Laputa toolchain recipe names only the base tarball. Verify manifests and checksums before reuse.",
      "On each native target capture TableGen executable identity and actual invocations, input closures and generated-header hashes from both builds; distinguish host tools from target outputs. Cross-host execution remains unproved.",
      "Compare installed manifests, archive members and actual Mesa archive link order. Run each relocated llvm-config for version, host target, targets built, cxxflags, ldflags, link-static libs and system-libs with the consumer components.",
      "Compare effective caches and compile commands, PIC and CPU flags, sysroots, libc++ configuration and zlib dependencies; link and run the actual Mesa proofs against both candidates on each target.",
      "No builds, runtime closure, reproducibility or equivalence are proved by this report.",
    ],
  }
  print (json.encode(report, pretty: true)?)
}
