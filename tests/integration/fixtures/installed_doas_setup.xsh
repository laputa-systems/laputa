##! Manual installs have no proof hooks. Run the user drill in place of the desktop proof after xinit starts services.
linux.mount(b"/run/proof.xsh", p"/usr/lib/laputa/tinyland-proof-launch.xsh", options: ["bind"])
linux.umount(p"/run", lazy: true)
