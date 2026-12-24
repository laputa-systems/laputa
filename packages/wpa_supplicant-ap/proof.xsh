##! wpa_supplicant-ap proof: the program is installed under its own name, away from the shipped one.
use pm.proof

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "wpa_supplicant-ap")
  proof.ensure(fp"{root}/usr/bin/wpa_supplicant-ap".executable()?, "wpa_supplicant-ap", "missing program")
  print "wpa_supplicant-ap ok"
}
