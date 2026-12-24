##! The access point of the Wi-Fi proof, for qualification guests only: `wpa_supplicant` with its access point mode, which the shipped one leaves out. No profile installs it.
use packages.wpa_supplicant.objects

## Package name.
export const name = "wpa_supplicant-ap"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The release; `wpa_supplicant` builds the same source.
export const ver = objects.version

## Package release revision.
export const rel = "1"

## Runtime dependencies.
export const deps = ["musl", "libnl3"]

## Host-side build dependencies.
export const mkdeps_host = ["llvm-toolchain", "linux-headers", "libnl3"]

## The pinned source.
export let upstream_sources = [objects.upstream_source]

## Installed package file tree.
export const filetree = [{path: p"usr/bin/wpa_supplicant-ap", kind: "binary"}]

# What upstream's Makefile adds for CONFIG_AP=y without RADIUS, accounting and VLANs.
const access_point_defs = ["-DCONFIG_AP", "-DCONFIG_NO_ACCOUNTING", "-DCONFIG_NO_RADIUS", "-DCONFIG_NO_VLAN", "-DEAP_SERVER", "-DEAP_SERVER_IDENTITY", "-DNEED_AP_MLME"]

const access_point_sources = [
  p"src/ap/ap_config.c",
  p"src/ap/ap_drv_ops.c",
  p"src/ap/ap_list.c",
  p"src/ap/ap_mlme.c",
  p"src/ap/authsrv.c",
  p"src/ap/beacon.c",
  p"src/ap/bss_load.c",
  p"src/ap/comeback_token.c",
  p"src/ap/ctrl_iface_ap.c",
  p"src/ap/dfs.c",
  p"src/ap/drv_callbacks.c",
  p"src/ap/eap_user_db.c",
  p"src/ap/hostapd.c",
  p"src/ap/hw_features.c",
  p"src/ap/ieee802_11.c",
  p"src/ap/ieee802_11_auth.c",
  p"src/ap/ieee802_11_ht.c",
  p"src/ap/ieee802_11_shared.c",
  p"src/ap/ieee802_1x.c",
  p"src/ap/interference.c",
  p"src/ap/neighbor_db.c",
  p"src/ap/pmksa_cache_auth.c",
  p"src/ap/rrm.c",
  p"src/ap/sta_info.c",
  p"src/ap/tkip_countermeasures.c",
  p"src/ap/utils.c",
  p"src/ap/wmm.c",
  p"src/ap/wpa_auth.c",
  p"src/ap/wpa_auth_glue.c",
  p"src/ap/wpa_auth_ie.c",
  p"src/crypto/aes-wrap.c",
  p"src/eap_common/eap_common.c",
  p"src/eap_server/eap_server.c",
  p"src/eap_server/eap_server_identity.c",
  p"src/eap_server/eap_server_methods.c",
  p"src/eapol_auth/eapol_auth_sm.c",
  p"src/pasn/pasn_responder.c",
  p"wpa_supplicant/ap.c",
]

## Build the program under a name of its own.
export proc build(dest: Path) [fs, process, env, error] {
  objects.install_programs(dest, [@objects.station_defs, @access_point_defs], [@objects.station_sources, @access_point_sources], [{name: "wpa_supplicant-ap", main: p"wpa_supplicant/main.c"}])
}
