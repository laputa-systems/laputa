const DRILL = p"/usr/lib/laputa-seat-drill"
DRILL.mkdir()
fp"/run/seat_guest.xsh".copy(to: fp"{DRILL}/seat_guest.xsh")
let table = p"/etc/inittab"
table.write(f"{table.read_text()?}::once:/usr/bin/xsh {DRILL}/seat_guest.xsh\n")
linux.umount(p"/run", lazy: true)
