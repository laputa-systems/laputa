#!/usr/bin/xsh
##! Entry point for the router-advertisement resolver listener of one interface.
##!
##! The entry script owns the termination hook: on TERM or INT it withdraws the
##! interface's resolver contribution, so a stopped listener leaves behind no
##! server whose lifetime nobody tracks any more.

type RaModule = module {
  export proc withdraw_maintained(interface: Str) [fs, time, error] -> Result[Str, Error]
  export proc listen_maintained(interface: Str) [fs, net, process, env, time, error] -> Result[Unit, Error]
}

const library = p"/usr/lib/laputa-net/ra_resolver.xsh"

proc withdraw(interface: Str) [fs, process, time, error] {
  let resolver = module.load(library)?.require(RaModule)?
  let _ = resolver.withdraw_maintained(interface)
}

on TERM [fs, process, time, error] {
  withdraw(args.get(0) ?? "eth0")
  exit 0
}

on INT [fs, process, time, error] {
  withdraw(args.get(0) ?? "eth0")
  exit 0
}

proc main(interface: Str) [fs, net, process, env, time, error] {
  let resolver = module.load(library)?.require(RaModule)?
  resolver.listen_maintained(interface)
}
