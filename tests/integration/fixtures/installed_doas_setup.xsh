##! Start the user drill once on the disposable copy of the manual install.
let program = p"/usr/lib/laputa/installed-doas-proof.xsh"
p"/run/proof.xsh".copy(to: program)
let table = p"/etc/inittab"
table.write(f"{table.read_text()?}::once:/usr/bin/xsh {program}\n")
linux.umount(p"/run", lazy: true)
