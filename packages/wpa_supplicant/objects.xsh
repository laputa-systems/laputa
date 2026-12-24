##! How the wpa_supplicant sources are compiled. The `wpa_supplicant` recipe builds the station from them, and `wpa_supplicant-ap` the access point that the Wi-Fi proof uses.
use pm.util as pm_util
use vmlib.c_build as make

## The release that both recipes build.
export const version = "2.12"

## Its pinned source.
export const upstream_source = {
  source: p"https://w1.fi/releases/wpa_supplicant-2.12.tar.gz",
  kind: "auto",
  architectures: [
    "all",
  ],
  checksums: [
    {
      arch: "all",
      sha256: "08e23937e16d0155e55cab2b51f51fbe10d80a1aa91c4e15442645059b737ef6",
    },
  ],
}

## What the station is compiled with.
export const station_defs = [
  "-DCONFIG_BACKEND_FILE",
  "-DCONFIG_BGSCAN",
  "-DCONFIG_BGSCAN_SIMPLE",
  "-DCONFIG_CRYPTO_INTERNAL",
  "-DCONFIG_CTRL_IFACE",
  "-DCONFIG_CTRL_IFACE_UNIX",
  "-DCONFIG_DEBUG_SYSLOG",
  "-DCONFIG_DRIVER_NL80211",
  "-DCONFIG_GETRANDOM",
  "-DCONFIG_INTERNAL_LIBTOMMATH",
  "-DCONFIG_INTERNAL_SHA384",
  "-DCONFIG_INTERNAL_SHA512",
  "-DCONFIG_MATCH_IFACE",
  "-DCONFIG_SHA256",
  "-DCONFIG_SME",
  "-DCONFIG_WNM",
  "-DLOG_HOSTAPD=LOG_DAEMON",
]

## The files of the station, without the main file of each program.
export const station_sources = [
  p"src/utils/base64.c",
  p"src/utils/bitfield.c",
  p"src/utils/common.c",
  p"src/utils/config.c",
  p"src/utils/crc32.c",
  p"src/utils/edit.c",
  p"src/utils/eloop.c",
  p"src/utils/ip_addr.c",
  p"src/utils/os_unix.c",
  p"src/utils/radiotap.c",
  p"src/utils/wpa_debug.c",
  p"src/utils/wpabuf.c",
  p"src/common/cli.c",
  p"src/common/ctrl_iface_common.c",
  p"src/common/hw_features_common.c",
  p"src/common/ieee802_11_common.c",
  p"src/common/ptksa_cache.c",
  p"src/common/wpa_common.c",
  p"src/common/wpa_ctrl.c",
  p"src/crypto/aes-internal-dec.c",
  p"src/crypto/aes-internal-enc.c",
  p"src/crypto/aes-internal.c",
  p"src/crypto/aes-omac1.c",
  p"src/crypto/aes-unwrap.c",
  p"src/crypto/crypto_internal.c",
  p"src/crypto/md5-internal.c",
  p"src/crypto/md5.c",
  p"src/crypto/random.c",
  p"src/crypto/rc4.c",
  p"src/crypto/sha1-internal.c",
  p"src/crypto/sha1-pbkdf2.c",
  p"src/crypto/sha1-prf.c",
  p"src/crypto/sha1.c",
  p"src/crypto/sha256-internal.c",
  p"src/crypto/sha256-prf.c",
  p"src/crypto/sha256.c",
  p"src/crypto/sha384-internal.c",
  p"src/crypto/sha512-internal.c",
  p"src/crypto/tls_none.c",
  p"src/rsn_supp/pmksa_cache.c",
  p"src/rsn_supp/preauth.c",
  p"src/rsn_supp/wpa.c",
  p"src/rsn_supp/wpa_ie.c",
  p"src/drivers/driver_common.c",
  p"src/drivers/driver_nl80211.c",
  p"src/drivers/driver_nl80211_capa.c",
  p"src/drivers/driver_nl80211_event.c",
  p"src/drivers/driver_nl80211_monitor.c",
  p"src/drivers/driver_nl80211_scan.c",
  p"src/drivers/drivers.c",
  p"src/drivers/linux_ioctl.c",
  p"src/drivers/netlink.c",
  p"src/drivers/rfkill.c",
  p"src/l2_packet/l2_packet_linux.c",
  p"wpa_supplicant/bgscan.c",
  p"wpa_supplicant/bgscan_simple.c",
  p"wpa_supplicant/bss.c",
  p"wpa_supplicant/bssid_ignore.c",
  p"wpa_supplicant/config.c",
  p"wpa_supplicant/config_file.c",
  p"wpa_supplicant/ctrl_iface.c",
  p"wpa_supplicant/ctrl_iface_unix.c",
  p"wpa_supplicant/eap_register.c",
  p"wpa_supplicant/events.c",
  p"wpa_supplicant/notify.c",
  p"wpa_supplicant/op_classes.c",
  p"wpa_supplicant/robust_av.c",
  p"wpa_supplicant/rrm.c",
  p"wpa_supplicant/scan.c",
  p"wpa_supplicant/sme.c",
  p"wpa_supplicant/twt.c",
  p"wpa_supplicant/wmm_ac.c",
  p"wpa_supplicant/wnm_sta.c",
  p"wpa_supplicant/wpa_supplicant.c",
  p"wpa_supplicant/wpas_glue.c",
]

## A program and its main file.
export type Program = {name: Str, main: Path}

## Compile SOURCES with DEFS in the unpacked release, link each of PROGRAMS from `wpa_supplicant/`, and install them below DEST.
export proc install_programs(dest: Path, defs: List[Str], sources: List[Path], programs: List[Program]) [fs, process, env, error] {
  let src = fs.cwd()?
  let objs = fp"{dest}/../objs"
  objs.mkdir()
  let cc = process.which("cc")?
  let triple = f"{pm_util.target_arch()?}-linux-musl"
  let cflags = ["-O2", "-Wall", "-ffunction-sections", "-fdata-sections"]
  let includes = ["-I", f"{src}/src", "-I", f"{src}/src/utils", "-I", f"{src}/wpa_supplicant", "-I", "/usr/include"]
  let ldflags = ["-L", "/usr/lib", "-lnl-3", "-lnl-genl-3", "-Wl,--gc-sections"]
  let shared = make.c_static_library({cc, triple, cflags, defs, includes, root: src, sources, out_dir: fp"{objs}/shared-objs", out: fp"{objs}/libwpa-common.a", deps: []})
  let multi = make.c_multi_program({
    cc,
    triple,
    cflags,
    defs,
    includes,
    root: src,
    out_dir: fp"{objs}/compile",
    groups: [],
    targets: [{name: program.name, groups: [], sources: [program.main], libs: [shared.output], ldflags, out: fp"{objs}/{program.name}", deps: shared.deps} for program in programs],
  })?
  make.run_tasks(shared.tasks.extend(multi.tasks), make.jobs()?)
  for program in programs {
    fs.install(multi.outputs.get(program.name)?, fp"{dest}/usr/bin/{program.name}", 0o755, parents: true, overwrite: true)
  }
}
