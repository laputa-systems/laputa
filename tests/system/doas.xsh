##! What /etc/doas.conf permits, and what doas says before it asks its service. The guest proofs run commands through the service.
use packages.laputa-doas.confine
use packages.laputa-doas.policy
use packages.laputa-doas.service
use packages.laputa-doas.start
use packages.laputa-doas.wire

const DOAS = p"packages/laputa-doas/doas.xsh"
const DRIVES = "/usr/lib/laputa/drives-root.xsh"
const LAPUTA = ["laputa", "1000", ":1000", ":laputa", ":10", ":wheel"]
const ROOT = ["root", "0"]

type Case = {rules: Str, argv: List[Str], answer: policy.Answer}

type Said = {code: Int, text: Str}

proc doas(ctx: TestContext, words: List[Str]) -> Result[Said, Error] {
  let output = fp"{test.temp_dir(ctx, name: "doas")?}/output"
  let status = process.run(process.command_argv(ctx.xsh_bin, ["xsh", DOAS.display(), "--", @words], stdin: p"/dev/null", stdout: output, stderr: output))?
  Ok(Said(code: status.shell_code()?, text: output.read_text()?))
}

test test_the_last_rule_that_matches_decides [error] {
  let installed = f"permit :wheel\npermit nopass root\npermit nopass :wheel as root cmd {DRIVES} args\n"
  let cases = [
    Case(rules: "", argv: ["id"], answer: .No),
    Case(rules: "permit nopass :wheel", argv: ["id"], answer: .Free),
    Case(rules: "permit nopass 1000 as 0", argv: ["id"], answer: .Free),
    Case(rules: "permit nopass anne", argv: ["id"], answer: .No),
    Case(rules: "permit nopass wheel", argv: ["id"], answer: .No),
    Case(rules: "permit nopass :wheel\ndeny laputa cmd reboot", argv: ["reboot"], answer: .No),
    Case(rules: "deny laputa cmd reboot\npermit nopass :wheel", argv: ["reboot"], answer: .Free),
    Case(rules: "permit nopass :wheel as anne", argv: ["id"], answer: .No),
    Case(rules: installed, argv: ["id"], answer: .Password),
    Case(rules: installed, argv: [DRIVES], answer: .Free),
    Case(rules: installed, argv: [DRIVES, ""], answer: .Password),
    Case(rules: installed, argv: [f"/{DRIVES}"], answer: .Password),
    Case(rules: installed, argv: ["drives-root.xsh"], answer: .Password),
  ]
  for item in cases {
    let answer = policy.decide(policy.parse(item.rules)?, LAPUTA, ROOT, item.argv)
    assert answer == item.answer, f"{item.rules}: {item.argv.join(" ")} gives {answer}"
  }
  assert policy.decide(policy.parse(installed)?, LAPUTA, ["anne", "1001"], [DRIVES]) == .Password, "a rule for root is not one for another user"
}

test test_a_line_that_is_not_understood_makes_the_whole_policy_wrong [error] {
  for line in [
    "allow :wheel", "permit", "permit nopass", "permit persist", "permit setenv :wheel", "permit setenv { A=1 :wheel", "permit setenv A=1 } :wheel", "permit { :wheel",
    "permit $USER", "permit :wheel cmd {id}", "deny nopass :wheel", "deny persist :wheel", "permit :wheel as", "permit :wheel cmd", "permit :wheel args", "permit :wheel args -u", "permit :wheel cmd id as root",
    "permit :wheel cmd \"/bin/id\"", "permit :wheel cmd /bin/\\id", "permit :wheel other",
  ] {
    assert policy.parse(f"permit nopass root\n{line}\n") is Err(_), line
  }
}

test test_options_of_an_older_policy_permit_the_same_and_give_nothing_more [error] {
  for options in ["persist", "keepenv", "nolog", "setenv { A=1 -B C=$D }", "setenv {A=1}", "persist keepenv setenv { }"] {
    let rules = policy.parse(f"permit {options} :wheel as root cmd id\npermit nopass {options} root\n")?
    assert rules == policy.parse("permit :wheel as root cmd id\npermit nopass root\n")?, options
  }
}

test test_more_rules_are_read_in_the_order_of_their_names [fs, error] { |ctx|
  let directory = fp"{test.temp_dir(ctx, name: "policy")?}/doas.d"
  assert policy.more_files(directory)? == []
  directory.mkdir()
  for name in ["zz.conf", "10-deny.conf", "note", "20.conf"] { fp"{directory}/{name}".write("") }
  assert [file.name for file in policy.more_files(directory)?] == ["10-deny.conf", "20.conf", "zz.conf"]
}

proc write_thread(thread: Path, status: Str, root: Path, network: Str) {
  fp"{thread}/ns".mkdir(parents: true)
  fp"{thread}/status".write(status)
  fp"{thread}/root".symlink(to: root)
  fp"{thread}/ns/user".symlink(to: p"user:[1]")
  fp"{thread}/ns/net".symlink(to: fp"net:[{network}]")
}

test test_a_caller_under_any_other_limit_is_confined [fs, error] { |ctx|
  let work = test.temp_dir(ctx, name: "confine")?
  let free = "Name:\txsh\nCapBnd:\t000001ffffffffff\nNoNewPrivs:\t0\nSeccomp:\t0\nSeccomp_filters:\t0\n"
  let own = fp"{work}/own"
  write_thread(own, free, work, "1")
  let other_root = fp"{work}/other"
  other_root.mkdir()
  for {name, status, root, network, bound} in [
    {name: "free", status: free.replace("xsh", with: "doas"), root: work, network: "1", bound: false},
    {name: "privileges", status: free.replace("NoNewPrivs:\t0", with: "NoNewPrivs:\t1"), root: work, network: "1", bound: true},
    {name: "calls", status: free.replace("Seccomp:\t0", with: "Seccomp:\t2"), root: work, network: "1", bound: true},
    {name: "filters", status: free.replace("Seccomp_filters:\t0", with: "Seccomp_filters:\t1"), root: work, network: "1", bound: true},
    {name: "capabilities", status: free.replace("CapBnd:\t000001ffffffffff", with: "CapBnd:\t0000000000000000"), root: work, network: "1", bound: true},
    {name: "missing", status: free.replace("CapBnd:\t000001ffffffffff\n", with: ""), root: work, network: "1", bound: true},
    {name: "namespace", status: free, root: work, network: "2", bound: true},
    {name: "root", status: free, root: other_root, network: "1", bound: true},
  ] {
    let caller = fp"{work}/{name}"
    write_thread(fp"{caller}/task/10", free, work, "1")
    write_thread(fp"{caller}/task/11", status, root, network)
    assert confine.confined(caller, own)? == bound, name
  }
  let gone = fp"{work}/gone"
  fp"{gone}/task/10".mkdir(parents: true)
  assert confine.confined(gone, own)?, "what cannot be read counts as confined"
  let empty = fp"{work}/empty"
  fp"{empty}/task".mkdir(parents: true)
  assert confine.confined(empty, own)?
  assert confine.confined(fp"{work}/free", fp"{work}/privileges/task/11") is Err(_), "a confined service permits nobody"
}

test test_a_limit_on_one_thread_of_a_real_process_is_found [fs, process, time, error] { |ctx|
  let work = test.temp_dir(ctx, name: "thread")?
  for {name, body, bound} in [
    {name: "free", body: "", bound: false},
    {name: "bound", body: "  linux.set_no_new_privs()", bound: true},
  ] {
    let program = fp"{work}/{name}.xsh"
    let ready = fp"{work}/{name}.ready"
    program.write(["proc main(ready: Path) [fs, process, time, error] {", body, "  ready.write(\"\")", "  time.sleep(1m)", "}", ""].join("\n"))
    let child = spawn process.command_argv(ctx.xsh_bin, ["xsh", program.display(), "--", ready.display()])?
    defer { let _ = process.kill(child.pid, signal: "KILL") }
    for _ in range(500) {
      break when ready.exists()?
      time.sleep(20ms)
    }
    assert ready.exists()?
    assert confine.confined(fp"/proc/{child.pid}")? == bound, name
  }
}

test test_a_message_has_one_time_limit_however_slowly_it_comes [fs, net, process, time, error] { |ctx|
  let work = test.temp_dir(ctx, name: "slow")?
  let socket = fp"{work}/s"
  let listener = unix.listen_stream(socket)?
  defer unix.close_fd(listener)
  let program = fp"{work}/slow.xsh"
  program.write("proc main(socket: Path) [net, process, time, error] {\n  let fd = unix.connect_stream(socket, 5s)?\n  let _ = unix.write_all_fd(fd, b\"\\x07\\x64\\0\\0\\0\")?\n  for _ in range(100) {\n    let _ = unix.write_all_fd(fd, b\"x\")?\n    time.sleep(200ms)\n  }\n}\n")
  let child = spawn process.command_argv(ctx.xsh_bin, ["xsh", program.display(), "--", socket.display()], stderr: p"/dev/null")?
  defer { let _ = process.kill(child.pid, signal: "KILL") }
  let connection = unix.accept_stream(listener, 10s)?
  defer unix.close_fd(connection)
  let started = time.monotonic()?
  assert wire.receive(connection, 4096, 1s) is Err(_)
  assert time.monotonic()? - started < 3000000000
}

test test_comments_and_blank_lines_are_no_rules [error] {
  let rules = policy.parse("# all\n\n  permit nopass :wheel # not deny\n\t\n")?
  assert rules.len() == 1 and rules[0].who == ":wheel" and rules[0].nopass
}

test test_the_policy_of_baselayout_is_understood [fs, error] {
  let rules = policy.parse(p"packages/baselayout/files/rootfs/etc/doas.conf".read_text()?)?
  assert policy.decide(rules, LAPUTA, ROOT, ["id"]) == .Free
  assert policy.decide(rules, ["anne", "1001", ":1001", ":anne"], ROOT, ["id"]) == .No
}

test test_a_policy_that_others_can_change_permits_nothing [fs, error] { |ctx|
  let file = fp"{test.temp_dir(ctx, name: "policy")?}/doas.conf"
  file.write("permit nopass :wheel\n", mode: 0o666)
  file.chmod(0o666)
  assert policy.load(file) is Err(_)
  for {uid, mode, own} in [
    {uid: 0, mode: 0o644, own: true},
    {uid: 0, mode: 0o755, own: true},
    {uid: 0, mode: 0o775, own: false},
    {uid: 0, mode: 0o777, own: false},
    {uid: 1000, mode: 0o755, own: false},
  ] { assert policy.only_roots(uid, mode) == own, f"{uid} {mode}" }
}

test test_commands_leave_room_for_the_screen_lock [error] {
  let commands = [service.Running(pid: 100 + number, uid: 1000, unlock: false) for number in range(32)]
  assert !service.has_room(1000, false, commands)
  assert service.has_room(1000, true, commands)
  assert service.has_room(1001, false, commands)
  assert service.has_room(0, false, commands)
  let questions = [service.Running(pid: 200 + number, uid: 1000, unlock: true) for number in range(8)]
  assert !service.has_room(1000, true, questions)
  assert service.has_room(1001, true, questions)
  assert service.has_room(1000, false, questions)
}

test test_a_program_is_a_whole_path_or_a_name_in_the_systems_directories [fs, error] {
  for name in ["./doas.xsh", "packages/laputa-doas/doas.xsh", "../bin/sh", "bin/sh", "/no/such/program"] { assert start.find(name)? == null, name }
  assert start.find("/bin/sh")? == p"/bin/sh"
  assert start.find("sh")? != null
}

test test_check_answers_without_the_service [fs, process, env, error] { |ctx|
  let file = fp"{test.temp_dir(ctx, name: "check")?}/doas.conf"
  let own = unix.id()?.uid
  file.write(f"permit nopass {own} as root cmd id\npermit {own} cmd ls\n")
  for {words, code, text} in [
    {words: ["id"], code: 0, text: "permit nopass"},
    {words: ["ls", "/"], code: 0, text: "permit"},
    {words: ["reboot"], code: 1, text: "deny"},
    {words: [], code: 0, text: ""},
  ] {
    let said = doas(ctx, ["-C", file.display(), @words])?
    assert said.code == code and said.text.trim() == text, f"{words.join(" ")}: {said.code} {said.text}"
  }
  file.write("permit everybody else\n")
  let said = doas(ctx, ["-C", file.display()])?
  assert said.code == 1 and "line 1" in said.text
}

test test_a_wrong_command_line_asks_nobody [fs, process, env, error] { |ctx|
  for words in [["-x", "id"], ["-u"], ["-unobody", "id"], ["-n"], ["-s", "id"], []] {
    let said = doas(ctx, words)?
    assert said.code == 1 and said.text != "", words.join(" ")
  }
}

test test_package_proof_rejects_writable_unlock [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "doas-proof")?
  let library = fp"{root}/usr/lib/laputa-doas"
  library.mkdir(parents: true)
  for name in ["unlock", "doas", "service", "request", "start", "confine", "policy", "wire"] {
    fp"{library}/{name}.xsh".write("", mode: 0o644)
  }
  let services = fp"{root}/usr/lib/xinit/services"
  services.mkdir(parents: true)
  fp"{services}/doas.xsh".write("")
  let bin = fp"{root}/usr/bin"
  bin.mkdir(parents: true)
  fp"{bin}/doas".symlink(to: p"../lib/laputa-doas/doas.xsh")
  let metadata = fp"{root}/var/lib/xsh-pm/packages/laputa-doas"
  metadata.mkdir(parents: true)
  fp"{metadata}/metadata.json".write("{}")
  let proof = process.command_argv(ctx.xsh_bin, ["xsh", "packages/laputa-doas/proof.xsh", "--", root.display()])
  assert process.run(proof)?.ok
  fp"{library}/unlock.xsh".chmod(0o666)
  assert !process.run(proof)?.ok, "the proof accepted a writable unlock helper"
}
