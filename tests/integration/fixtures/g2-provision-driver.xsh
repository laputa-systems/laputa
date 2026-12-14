##! First-boot provisioning of the G2 lifecycle state tree.
use system.first_boot

proc main(...argv: List[Str]) [fs, error] {
  let root = Path(argv[0])
  let operator = argv[1]
  let hostname = argv[2]
  let key = argv[3]
  let document = f"hostname {hostname}\noperator {operator}\nauthorized-key {key}\nnetwork dhcp\ntailscale no\nidentity restore\n"
  first_boot.apply(root, document)?
  print "applied"
}
main(@args)?
