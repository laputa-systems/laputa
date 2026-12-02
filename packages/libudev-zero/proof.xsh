##! XSH module `proof` package and build operations.
use pm.proof
use pm.util as pm_util

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "libudev-zero")
  proof.target_elf(root, p"usr/lib/libudev.so.1", "libudev-zero")
  let usb = fp"{root}/usr/share/hwdata/usb.ids".read_text()?
  proof.ensure("\n1d6b  Linux Foundation\n\t0001  1.1 root hub\n" in usb, "proof-libudev-zero", "runtime USB database lacks a vendor and product")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print "libudev-zero ok: cross-built"
    return
  }

  let cc = process.which("cc")?
  let tmp = fp"{root}/var/tmp/proof-libudev-zero"
  tmp.remove()
  tmp.mkdir(true)
  defer tmp.remove()

  fp"{tmp}/proof-libudev.c".write(
    """#include <stdio.h>
#include <string.h>
#include <libudev.h>

static int null_device(struct udev *udev, const char *pattern) {
  struct udev_enumerate *e = udev_enumerate_new(udev);
  if (e == NULL) return -1;
  if (udev_enumerate_add_match_subsystem(e, "mem") < 0 ||
      (pattern != NULL && udev_enumerate_add_match_sysname(e, pattern) < 0) ||
      udev_enumerate_scan_devices(e) < 0) {
    udev_enumerate_unref(e);
    return -1;
  }
  int found = 0;
  struct udev_list_entry *entry;
  udev_list_entry_foreach(entry, udev_enumerate_get_list_entry(e)) {
    struct udev_device *dev = udev_device_new_from_syspath(udev, udev_list_entry_get_name(entry));
    if (dev == NULL) continue;
    const char *node = udev_device_get_devnode(dev);
    const char *subsystem = udev_device_get_subsystem(dev);
    if (node != NULL && strcmp(node, "/dev/null") == 0 && subsystem != NULL && strcmp(subsystem, "mem") == 0) found = 1;
    udev_device_unref(dev);
  }
  udev_enumerate_unref(e);
  return found;
}

int main(void) {
  struct udev *udev = udev_new();
  if (udev == NULL) return 1;
  const struct { const char *pattern; int expected; } cases[] = {
    { NULL, 1 },
    { "null", 1 },
    { "[m-o]ull", 1 },
    { "[n-a]ull", 0 },
    { "absent", 0 },
  };
  int failed = 0;
  for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
    int found = null_device(udev, cases[i].pattern);
    if (found != cases[i].expected) {
      printf("pattern %s: found=%d expected=%d\\n", cases[i].pattern ? cases[i].pattern : "(none)", found, cases[i].expected);
      failed = 1;
    }
  }
  udev_unref(udev);
  return failed;
}
""",
  )

  let binary = fp"{tmp}/proof-libudev"
  run $cc fp"{tmp}/proof-libudev.c" f"-I{root}/usr/include" f"-L{root}/usr/lib" "-ludev" "-o" $binary

  let loader = fp"{root}/usr/lib/ld-musl-{pm_util.target_arch()?}.so.1"
  env ({
    LD_LIBRARY_PATH: fp"{root}/usr/lib".display(),
  }) {
    run $loader $binary
  }

  print "libudev-zero ok: enumerated /dev/null with sysname filters"
}
