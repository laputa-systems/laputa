##! Aurora Mesa runtime for Apple Silicon from the pinned Aurora source.
use pm.env as pm_env
use pm.meson as pm_meson

## Package recipe export.
export const name = "mesa-aurora"

## Package recipe export.
export const package_kind = "payload"

## Package recipe export.
export const ver = "27.0.0"

## Package recipe export.
export const rel = "1"

## Package recipe export.
export const architectures = ["aarch64"]

## Package recipe export.
export const deps = ["musl", "libdrm"]

## Package recipe export.
export const mkdeps_host = [
  "llvm-toolchain",
  "linux-headers",
  "gluon",
  "pkgconf",
  "libdrm",
]

## Package recipe export.
export const mkdeps_target: List[Str] = []

## Package recipe export.
export const upstream_sources = [
  {
    source: p"https://github.com/aurora-silicon/mesa/archive/6e98bc6c8765cdc25fcf0a51d140827123203449.tar.gz",
    kind: "auto",
    architectures: ["all"],
    checksums: [
      {arch: "all", sha256: "ec9a2bc0710804da536c70943a8fe9f2ae51141d8f02acce2f97473a0aae4601"},
    ],
  },
  {
    source: p"files/mesa-drm-shim-musl.patch",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "SKIP"}],
  },
  {
    source: p"files/mesa-agx-scalar-channels.patch",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "SKIP"}],
  },
  {
    source: p"files/generated/mesa-aurora-27.0.0-generated-1.tar.xz => generated",
    kind: "archive",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "4116d3e8f56e4e3725d5c4f22077df9ca2b1c4fec2068ba90ae3986807447158"}],
  },
  {
    source: p"files/generated/mesa-aurora-27.0.0-generated-2.tar.xz => generated2",
    kind: "archive",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "cb9500c7ac1f2e8a83303818522c795d1e06cdc79d210dd0b3b4af6026f55f30"}],
  },
]

## Package recipe export.
export const filetree = [
  {path: p"usr/lib/gbm/dri_gbm.so", kind: "binary"},
  {path: p"usr/lib/libEGL.so.1", kind: "binary"},
  {path: p"usr/lib/libGLESv2.so.2", kind: "binary"},
  {path: p"usr/lib/libgbm.so.1", kind: "binary"},
  {path: p"usr/lib/libgallium-27.0.0-devel.so", kind: "binary"},
  {path: p"usr/share/licenses/mesa-aurora", kind: "tree"},
]

const mesa_options = [
  "-Dbuildtype=release",
  "-Doptimization=2",
  "-Dplatforms=",
  "-Dgallium-drivers=aurora",
  "-Dvulkan-drivers=",
  "-Degl=enabled",
  "-Dgbm=enabled",
  "-Dgles2=enabled",
  "-Dgles1=disabled",
  "-Dopengl=true",
  "-Dllvm=disabled",
  "-Dglx=disabled",
  "-Dxlib-lease=disabled",
  "-Dvalgrind=disabled",
  "-Dlibunwind=disabled",
  "-Dzstd=disabled",
  "-Dexpat=disabled",
  "-Dxmlconfig=disabled",
  "-Dzlib=disabled",
  "-Dlmsensors=disabled",
  "-Dshader-cache=disabled",
  "-Dgallium-va=disabled",
  "-Dvideo-codecs=",
  "-Dtools=",
  "-Dbuild-tests=false",
  "-Dmesa-clc=system",
  "-Dprecomp-compiler=system",
]

const vendored_generator = "build-support/laputa-vendored-output.xsh"

error MesaBuildError = Failed(kind: Str, message: Str)

type TextReplacement = {old: Str, new: Str}

proc replace_once(text: Str, file: Str, old: Str, new: Str) [error] -> Result[Str, Error] {
  if old not in text {
    return Err(
      MesaBuildError.Failed(kind: "mesa-patch", message: f"{file} no longer contains the text this recipe replaces:\n{old}"),
    )
  }

  text.replace(old, with: new)
}

proc patch_file(file: Path, replacements: List[TextReplacement]) {
  var text = file.read_text()?

  for replacement in replacements {
    text = replace_once(text, file.display(), replacement.old, replacement.new)?
  }

  file.write(text)
}

proc write_vendored_generator() {
  let script = fp"{vendored_generator}"

  script.write(
    """#!/bin/xsh
error VendoredOutputError = Missing(command: Str)

proc main(...argv: List[Str]) [error] {
  Err(VendoredOutputError.Missing(f"this Mesa generator output is not vendored: {argv.join(" ")}"))?
}

main(@args)?
""",
    mode: 0o755,
  )
}

proc patch_build() {
  write_vendored_generator()

  patch_file(
    p"meson.build",
    [
      {
        old: """if get_option('mesa-clc') == 'system'
  prog_mesa_clc = find_program('mesa_clc', native : true)
  prog_vtn_bindgen2 = find_program('vtn_bindgen2', native : true)""",
        new: """if get_option('mesa-clc') == 'system'
  prog_mesa_clc = find_program(meson.project_source_root() / 'build-support/laputa-vendored-output.xsh', native : true)
  prog_vtn_bindgen2 = find_program(meson.project_source_root() / 'build-support/laputa-vendored-output.xsh', native : true)""",
      },
      {
        old: """prog_glslang = find_program(
  'glslangValidator',
  native : true,
  required : with_vulkan_overlay_layer or with_aco_tests or with_bvh
)

if prog_glslang.found()
  _glslang_version = run_command(prog_glslang, ['--version'], check : false).stdout().split(':')[2]
  # Check if glslang has depfile support. Support was added in 11.3.0, but
  # Windows path support was broken until 11.9.0.
  #
  # It is intentional to check the build machine, since we need to ensure that
  # glslang will output valid paths on the build platform
  _glslang_check = build_machine.system() == 'windows' ? '>= 11.9.0' : '>= 11.3.0'
  if _glslang_version.version_compare(_glslang_check)
    glslang_depfile = ['--depfile', '@DEPFILE@']
  else
    glslang_depfile = []
  endif
  if with_bvh and _glslang_version.version_compare('< ' + _glslang_preamble_version)
    error('glslang >= ' + _glslang_preamble_version + ' is required.')
  endif
  if run_command(prog_glslang, [ '--quiet', '--version' ], check : false).returncode() == 0
    glslang_quiet = ['--quiet']
  else
    glslang_quiet = []
  endif
endif
""",
        new: """prog_glslang = find_program(meson.project_source_root() / 'build-support/laputa-vendored-output.xsh', native : true)
glslang_depfile = []
glslang_quiet = []
""",
      },
      {
        old: """# Find a python executable that meets our version requirement.
# - On Windows, a venv has no versioned aliased to 'python'.
# - On RHEL 9, python3 is 3.9, so we must use python3.12.
python_version_req = '>= 3.10'
python_exec_list = ['python3.16', 'python3.15', 'python3.14', 'python3.13',
                    'python3.12', 'python3.11', 'python3.10', 'python3', 'python']

# Tuples of version required for that module, and optional condition without
# which the module is not required. If any version will do, use the special
# version ''.
python_required_modules = {
  'docutils': { 'version': '', 'required_if': get_option('html-docs').enabled() },
  'hawkmoth': { 'version': '0.16', 'required_if': get_option('html-docs').enabled() },
  'mako': { 'version': '0.8', 'required_if': true },
  'pycparser': { 'version': '2.20', 'required_if': with_gallium_etnaviv },
  'sphinx': { 'version': '', 'required_if': get_option('html-docs').enabled() },
  'yaml': { 'version': '', 'required_if': true },
}

any_python_found = false
foreach p : python_exec_list
  prog_python = find_program(p, required : false, version : python_version_req)
  if not prog_python.found()
    continue
  endif

  any_python_found = true

  has_version_module = run_command(
    prog_python, '-c',
    '''
try:
    from packaging.version import Version
except:
    from distutils.version import StrictVersion as Version
''', check: false)
  if has_version_module.returncode() != 0
    continue
  endif

  missing_modules = []
  foreach module_name, module : python_required_modules
    if not module['required_if']
      continue
    endif
    if module['version'] == ''
      if run_command(prog_python, '-c', 'import '+ module_name, check: false).returncode() != 0
        missing_modules += module_name
      endif
    else
      if run_command(prog_python, '-c', '''
try:
    from packaging.version import Version
except:
    from distutils.version import StrictVersion as Version

import @0@
assert Version(@0@.__version__) >= Version("@1@")
      '''.format(module_name, module['version']), check: false).returncode() != 0
        missing_modules += module_name + ' >= ' + module['version']
      endif
      # }}
    endif
  endforeach

  if missing_modules.length() > 0
    continue
  endif

  break
endforeach

if not any_python_found
  error('Python ' + python_version_req + ' not found')
endif

if has_version_module.returncode() != 0
  error('One of Python ' + python_version_req + ' packaging or distutils module is required.')
endif

if missing_modules.length() > 0
  warning('Python ' + python_version_req + ' found but is missing some required modules:')
  foreach module : missing_modules
    warning('- ' + module)
  endforeach
  error('Please install the missing modules and try again')
endif

""",
        new: """prog_vendored = find_program(meson.project_source_root() / 'build-support/laputa-vendored-output.xsh')
prog_python = prog_vendored

""",
      },
      {
        old: """yacc_is_bison = true
needs_flex_bison = with_any_opengl or with_freedreno_vk or with_intel_tools or with_gallium

if build_machine.system() == 'windows'
  # Prefer the winflexbison versions, they're much easier to install and have
  # better windows support.

  prog_flex = find_program('win_flex', required : false)
  if prog_flex.found()
    # windows compatibility (uses <io.h> instead of <unistd.h> and _isatty,
    # _fileno functions)
    prog_flex = [prog_flex, '--wincompat']
  else
    prog_flex = [find_program('flex', 'lex', required : needs_flex_bison, disabler : true)]
  endif
  # Force flex to use const keyword in prototypes, as relies on __cplusplus or
  # __STDC__ macro to determine whether it's safe to use const keyword
  prog_flex += '-DYY_USE_CONST='

  prog_flex_cpp = prog_flex
  # Convince win_flex to use <inttypes.h> for C++ files
  # Note that we are using a C99 version here rather than C11,
  # because using a C11 version can cause the MSVC CRT headers to define
  # static_assert to _Static_assert, which breaks other parts of the CRT
  prog_flex_cpp += '-D__STDC_VERSION__=199901'

  prog_bison = find_program('win_bison', required : false)
  if not prog_bison.found()
    prog_bison = find_program('bison', 'yacc', required : needs_flex_bison, disabler : true)
  endif
else
  prog_bison = find_program('bison', required : false)

  if not prog_bison.found()
    prog_bison = find_program('byacc', required : needs_flex_bison, disabler : true)
    yacc_is_bison = false
  endif

  # Disable deprecated keyword warnings, since we have to use them for
  # old-bison compat.  See discussion in
  # https://gitlab.freedesktop.org/mesa/mesa/merge_requests/2161
  if find_program('bison', required : false, version : '> 2.3').found()
    prog_bison = [prog_bison, '-Wno-deprecated']
  endif

  prog_flex = find_program('flex', required : needs_flex_bison, disabler : true)
  prog_flex_cpp = prog_flex
endif

""",
        new: """yacc_is_bison = true
needs_flex_bison = with_any_opengl or with_freedreno_vk or with_intel_tools or with_gallium
prog_bison = find_program(meson.project_source_root() / 'build-support/laputa-vendored-output.xsh')
prog_flex = prog_bison
prog_flex_cpp = prog_bison

""",
      },
      {
        old: "dep_m = cc.find_library('m', required : false)",
        new: "dep_m = declare_dependency(link_args : ['-lm'])",
      },
      {
        old: "dep_libudev = dependency('libudev', required : false)",
        new: """dep_libudev = dependency('libudev', required : false)
message('libudev found: ' + dep_libudev.found().to_string())""",
      },
    ],
  )

  patch_file(
    p"src/aurora/clc/meson.build",
    [
      {
        old: """if get_option('precomp-compiler') == 'system'
  prog_asahi_clc = find_program('asahi_clc', native : true)""",
        new: """if get_option('precomp-compiler') == 'system'
  prog_asahi_clc = find_program(meson.project_source_root() / 'build-support/laputa-vendored-output.xsh', native : true)""",
      },
    ],
  )
}

type NinjaSplit = {kept: List[Str], vendored: List[Str]}

proc edge_outputs(build_line: Str) [error] -> Result[List[Str], Error] {
  let head = build_line.byte_slice(6).split(": ")[0]

  if "$" in head or "|" in head {
    return Err(
      MesaBuildError.Failed(kind: "mesa-ninja", message: f"unexpected escaped or implicit outputs: {build_line}"),
    )
  }

  head.split(" ")
}

proc split_edge(split: NinjaSplit, block: List[Str]) -> Result[NinjaSplit] {
  return split when block.is_empty()

  for line in block {
    if line.trim().starts_with("COMMAND = ") and vendored_generator in line {
      return {kept: split.kept, vendored: split.vendored.extend(edge_outputs(block[0])?)}
    }
  }

  {kept: split.kept.extend(block), vendored: split.vendored}
}

proc stage_vendored_outputs() {
  let ninja = p"build/build.ninja"
  var split: NinjaSplit = NinjaSplit(kept: [], vendored: [])
  var block = []

  for line in ninja.read_text()?.split("\n") {
    if ! block.is_empty() and line.starts_with(" ") {
      block += [line]
      continue
    }

    split = split_edge(split, block)?
    block = []

    if line.starts_with("build ") {
      block = [line]
    } else {
      split = {kept: split.kept.push(line), vendored: split.vendored}
    }
  }

  split = split_edge(split, block)?
  ninja.write(split.kept.join("\n"))
  let generated = [p"generated", p"generated2"]
  let allowed = {output: true for output in split.vendored}
  let unvendored: List[Str] = collect {
    for output in split.vendored {
      var staged = false
      for root in generated {
        let source = root / output
        if source.exists() {
          fs.install(source, fp"build/{output}", 0o644, parents: true, overwrite: true)
          staged = true
        }
      }
      yield output when !staged
    }
  }

  for root in generated {
    let resolved = root.resolve()?
    for entry in fs.walk(resolved, gitignore: false)? |> where .kind == "file" {
      let output = entry.path.strip_prefix(resolved)?.display()
      if !(output in allowed) {
        return Err(
          MesaBuildError.Failed(kind: "mesa-generated", message: f"vendored {output} has no generator edge in this configuration"),
        )
      }
    }
  }

  print f"mesa-aurora: staged {split.vendored.len() - unvendored.len()} vendored outputs; unvendored: {unvendored.join(" ")}"
}

## Package recipe export.
export proc build(dest: Path) [fs, process, env, error] {
  let jobs_flag = f"-j{cpu.count()}"
  let pc = pm_env.pkg_config_context()?
  let setup_args = pm_meson.setup_args(mesa_options)

  for patch_file in [p"mesa-drm-shim-musl.patch", p"mesa-agx-scalar-channels.patch"] {
    let _ = patch.apply(p".", patch_file.read_text()?, 1)?
  }

  patch_build()

  env ({
    PATH: f"{pc.pkg_config_sysroot}/usr/lib/llvm-static/bin:{e"PATH" ?? ""}",
    LD_LIBRARY_PATH: pc.ld_library_path,
    PKG_CONFIG: pc.pkg_config,
    PKG_CONFIG_LIBDIR: pc.pkg_config_libdir,
    PKG_CONFIG_PATH: pc.pkg_config_path,
    PKG_CONFIG_SYSROOT_DIR: pc.pkg_config_sysroot,
  }) {
    run meson @setup_args
    stage_vendored_outputs()
    run ninja "-C" "build" $jobs_flag
    tempdir tmp {
      let installed = tmp / "installed"
      env ({DESTDIR: installed.display()}) {
        run meson "install" "-C" "build"
      }
      for name in ["libgallium-27.0.0-devel.so", "libgbm.so.1", "libEGL.so.1", "libGLESv2.so.2", "gbm/dri_gbm.so"] {
        let source = (installed / "usr/lib" / name).resolve()?
        fs.install(source, dest / "usr/lib" / name, 0o755, parents: true, overwrite: true)
      }
      let notices = dest / "usr/share/licenses/mesa-aurora"
      fs.install(p"docs/license.rst", notices / "license.rst", 0o644, parents: true, overwrite: true)
      let licenses = p"licenses".resolve()?
      for entry in fs.walk(licenses, gitignore: false)? {
        if entry.kind == "file" {
          let relative = entry.path.strip_prefix(licenses)?
          fs.install(entry.path, notices / "licenses" / relative, 0o644, parents: true, overwrite: true)
        }
      }
    }
  }
}
