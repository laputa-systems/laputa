use system.qemu
use vmlib.vm

proc main(...args: List[Str]) [process, net, time, io, error] {
  if args[1] == "caught-timeout" or args[1] == "caught-error" {
    let timeout = if args[1] == "caught-timeout" { 200 } else { 2000 }
    match vm.qmp_run(Path(args[0]), [], timeout) {
      Err(vm.QmpError.Protocol {message: _}) => {},
      else => fail "expected QMP protocol failure",
    }
    assert io.stdin_line()? == "release"
    print "caught"
    return
  }
  if args[1] == "blockstats" {
    for row in qemu.qmp_query_blockstats(Path(args[0]), 2000)? {
      print f"{row.device}|{row.node_name}|{row.rd_bytes}|{row.wr_bytes}|{row.rd_operations}|{row.wr_operations}"
    }
    return
  }
  if args[1] == "stop" or args[1] == "cont" {
    let control = if args[1] == "stop" { vm.QemuStop } else { vm.QemuContinue }
    vm.qemu_control(Path(args[0]), control)?
    print "ok"
    return
  }
  let kind = if args[1] == "mutation" { vm.QmpMutation } else { vm.QmpReadOnly }
  let steps = if args[1] == "backpressure" {
    let payload = bytes.zero(3145728)?.base64()
    [vm.QmpExecute("query-status", json.encode({payload})?, kind)]
  } else if args[1] == "multi" or args[1] == "slow-multi" {
    [vm.QmpExecute("query-status", "{}", kind), vm.QmpDelay(1), vm.QmpExecute("query-name", "{}", kind)]
  } else {
    [vm.QmpExecute("query-status", "{}", kind)]
  }
  let timeout = if args[1] == "flood" or args[1] == "slow-multi" { 200 } else if args[1] == "backpressure" { 10000 } else { 2000 }
  vm.qmp_run_until(Path(args[0]), steps, time.monotonic()? + timeout * 1000000)?
  print "ok"
}
