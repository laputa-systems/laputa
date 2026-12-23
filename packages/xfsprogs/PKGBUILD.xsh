##! Build mkfs.xfs and xfs_repair from xfsprogs with the package task graph and no shell.
use pm.util as pm_util
use vmlib.c_build as make

## Package name.
export const name = "xfsprogs"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Upstream xfsprogs release. Its series is never newer than the packaged kernel's, because mkfs.xfs enables features by default that older kernels refuse to mount.
export const ver = "7.2.1"

## Package release.
export const rel = "1"

## Runtime linkage is musl. The libraries xfsprogs needs are linked into its two programs.
export const deps = ["musl"]

## clang and the kernel ioctl headers.
export const mkdeps_host = ["llvm-toolchain", "linux-headers"]

## The generated inputs describe an LP64 little-endian target, which both architectures are.
export const architectures = ["x86_64", "aarch64"]

## Upstream xfsprogs and the sources of its three small libraries: userspace-rcu, inih, and libuuid from e2fsprogs. files/blkid.c stands in for util-linux's libblkid, of which only the device topology is used.
export const upstream_sources = [
  {
    source: p"https://mirrors.edge.kernel.org/pub/linux/utils/fs/xfs/xfsprogs/xfsprogs-VERSION.tar.xz",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "c45f5fd81fdebcdae61938fcfdff86c9960b39fc89a06df633730d93876cd27d"}],
  },
  {
    source: p"https://lttng.org/files/urcu/userspace-rcu-0.15.7.tar.bz2 => userspace-rcu",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "2556b83adc0f9b3ac8024e613e17d014d04c4c49110604ce55fcb14eae32edd3"}],
  },
  {
    source: p"https://github.com/benhoyt/inih/archive/611ab51f8dd7ec583543815b0de693495045fbf8.tar.gz => inih",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "335de1a0303c9c23e72132d20ea1e70ae5f35a7475312b0047bf809ac8f97f3f"}],
  },
  {
    source: p"https://mirrors.edge.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/v1.47.4/e2fsprogs-1.47.4.tar.xz => e2fsprogs",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "fd5bf388cbdbe006a3d3b318d983b2948382440acc85a87f1e7d108653e8db0b"}],
  },
]

## The formatter and the offline repair tool of an installed state partition.
export const filetree = [{path: p"usr/bin/mkfs.xfs", kind: "binary"}, {path: p"usr/bin/xfs_repair", kind: "binary"}]

const urcu_stems = "urcu urcu-pointer compat_arch compat_futex wfqueue wfcqueue wfstack"

const uuid_stems = "clear compare copy gen_uuid isnull pack parse unpack unparse uuid_time"

const libfrog_stems = "avl64 bitmap bulkstat convert crc32 file_exchange flagmap fsgeom fsproperties fsprops getparents histogram healthevent file_attr list_sort linux logging paths projects ptvar quotactl radix-tree randbytes scrub systemd util workqueue zones"

const libxfs_stems = "buf_mem cache defer_item init inode iunlink kmem listxattr logitem rdwr topology trans util xfblob xfile xfs_ag xfs_ag_resv xfs_alloc xfs_alloc_btree xfs_attr xfs_attr_leaf xfs_attr_remote xfs_bit xfs_bmap xfs_bmap_btree xfs_btree xfs_btree_mem xfs_btree_staging xfs_da_btree xfs_defer xfs_dir2 xfs_dir2_block xfs_dir2_data xfs_dir2_leaf xfs_dir2_node xfs_dir2_sf xfs_dquot_buf xfs_exchmaps xfs_group xfs_ialloc xfs_iext_tree xfs_inode_buf xfs_inode_fork xfs_inode_util xfs_ialloc_btree xfs_metadir xfs_metafile xfs_log_rlimit xfs_parent xfs_refcount xfs_refcount_btree xfs_rtrefcount_btree xfs_rmap xfs_rmap_btree xfs_rtbitmap xfs_rtgroup xfs_rtrmap_btree xfs_sb xfs_symlink_remote xfs_trans_inode xfs_trans_resv xfs_trans_space xfs_types xfs_zones"

const libxlog_stems = "xfs_log_recover util"

const libxcmd_stems = "command input help quit"

const mkfs_stems = "proto xfs_mkfs"

const repair_stems = "agheader agbtree attr_repair avl bulkload bmap bmap_repair btree da_util dino_chunks dinode dir2 globals incore_bmc incore incore_ext incore_ino init phase1 phase2 phase3 phase4 phase5 phase6 phase7 pptr prefetch progress quotacheck rcbag_btree rcbag rmap rt rtrefcount_repair rtrmap_repair sb scan slab strblobs threads versions zoned xfs_repair"

# What userspace-rcu's configure writes for a 64-bit musl target.
const urcu_config = """#define CONFIG_RCU_SMP 1
#define CONFIG_RCU_TLS 1
#define CONFIG_RCU_HAVE_CLOCK_GETTIME 1
#define CONFIG_RCU_HAVE_MULTIFLAVOR 1
"""

const uuid_config = """#define HAVE_GETRANDOM 1
#define HAVE_STDLIB_H 1
#define HAVE_SYS_IOCTL_H 1
#define HAVE_SYS_RANDOM_H 1
#define HAVE_SYS_SYSCALL_H 1
#define HAVE_SYS_TIME_H 1
#define HAVE_UNISTD_H 1
"""

# The headers `make install-headers` links under include/xfs.
const public_headers = {
  libxfs: ["xfs_fs.h", "xfs_types.h", "xfs_da_format.h", "xfs_format.h", "xfs_log_format.h"],
  include: ["handle.h", "jdm.h", "linux.h", "xfs.h", "xqm.h", "xfs_fs_compat.h", "xfs_arch.h"],
}

pure c_sources(stems: Str) -> List[Path] {
  [fp"{stem}.c" for stem in stems.words()]
}

proc stage_generated(files: Path) {
  p"userspace-rcu/include/urcu/config.h".write(urcu_config)
  p"e2fsprogs/lib/uuid/config.h".write(uuid_config)
  p"e2fsprogs/lib/uuid/uuid_types.h".write("#include <stdint.h>\n")
  p"e2fsprogs/lib/uuid/uuid.h.in".copy(to: p"e2fsprogs/lib/uuid/uuid.h", overwrite: true)
  # Written by upstream's libfrog/gen_crc32table.c, which a cross build cannot run.
  fp"{files}/crc32table.h".copy(to: p"libfrog/crc32table.h", overwrite: true)
  p"include/xfs".mkdir()
  for header in public_headers.libxfs { fp"libxfs/{header}".copy(to: fp"include/xfs/{header}", overwrite: true) }
  for header in public_headers.include { fp"include/{header}".copy(to: fp"include/xfs/{header}", overwrite: true) }
}

## Compile and install mkfs.xfs and xfs_repair. The recipe never runs configure, make, or a shell.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let triple = f"{pm_util.target_arch()?}-linux-musl"
  let configured_root = e"LAPUTA_ROOT" ?? ""
  let root = if configured_root == "/" { "" } else { configured_root }
  let files = fp"{e"XSH_PM_RECIPE_DIR"?}/files"
  stage_generated(files)

  let cflags = ["-O2", "-pthread", "-funsigned-char", "-fno-strict-aliasing", "-Wno-address-of-packed-member"]
  let base_defs = ["-D_GNU_SOURCE", "-D_FILE_OFFSET_BITS=64"]
  let system_includes = [f"-I{root}/usr/include"]
  let urcu_includes = ["-Iuserspace-rcu/include", "-Iuserspace-rcu/src", @system_includes]
  let defs = [
    @base_defs,
    "-D_LGPL_SOURCE",
    "-DNDEBUG",
    f"-DVERSION=\"{ver}\"",
    "-DPACKAGE=\"xfsprogs\"",
    "-DLOCALEDIR=\"/usr/share/locale\"",
    "-DHAVE_LIBURCU_ATOMIC64",
    "-DHAVE_MEMFD_CREATE",
    "-DHAVE_GETRANDOM_NONBLOCK",
    "-DHAVE_GETFSMAP",
    "-DOVERRIDE_SYSTEM_STATX",
  ]
  let includes = [
    f"-I{files}",
    "-Iinclude",
    "-Ilibxfs/stubs",
    "-Ilibxfs",
    "-I.",
    "-Iuserspace-rcu/include",
    "-Iinih",
    "-Ie2fsprogs/lib",
    @system_includes,
  ]

  let archives = [
    {name: "xfs", dir: p"libxfs", sources: c_sources(libxfs_stems), defs: defs, includes: includes},
    {name: "xlog", dir: p"libxlog", sources: c_sources(libxlog_stems), defs: defs, includes: includes},
    {name: "xcmd", dir: p"libxcmd", sources: c_sources(libxcmd_stems), defs: defs, includes: includes},
    {name: "frog", dir: p"libfrog", sources: c_sources(libfrog_stems), defs: defs, includes: includes},
    {name: "urcu", dir: p"userspace-rcu/src", sources: c_sources(urcu_stems), defs: [@base_defs, "-DRCU_MEMBARRIER"], includes: urcu_includes},
    {name: "uuid", dir: p"e2fsprogs/lib/uuid", sources: c_sources(uuid_stems), defs: base_defs, includes: ["-Ie2fsprogs/lib", @system_includes]},
    {name: "ini", dir: p"inih", sources: c_sources("ini"), defs: base_defs, includes: system_includes},
    {name: "blkid", dir: files, sources: c_sources("blkid"), defs: base_defs, includes: [f"-I{files}", @system_includes]},
  ]
  let libraries = [
    make.c_static_library({
      cc,
      triple,
      cflags,
      defs: item.defs,
      includes: [f"-I{item.dir}", @item.includes],
      root: item.dir,
      sources: item.sources,
      out_dir: fp"obj/{item.name}",
      out: fp"obj/lib{item.name}.a",
      deps: [],
    })
    for item in archives
  ]
  let libs = [library.output for library in libraries]
  let programs = [
    make.c_program({
      cc,
      triple,
      cflags,
      defs,
      includes: [f"-I{item.dir}", @includes],
      root: item.dir,
      sources: c_sources(item.stems),
      out_dir: fp"obj/{item.dir}",
      out: fp"obj/{item.dir}-bin",
      libs,
      ldflags: [f"-L{root}/usr/lib", "-pthread"],
      deps: [lib.display() for lib in libs],
    })
    for item in [{dir: p"mkfs", stems: mkfs_stems}, {dir: p"repair", stems: repair_stems}]
  ]

  make.run_tasks([task for target in [@libraries, @programs] for task in target.tasks], make.jobs()?)
  fs.install(programs[0].output, fp"{dest}/usr/bin/mkfs.xfs", 0o755, parents: true, overwrite: true)
  fs.install(programs[1].output, fp"{dest}/usr/bin/xfs_repair", 0o755, parents: true, overwrite: true)
}
