##! What /etc/doas.conf permits, and what doas says before it asks its service. The guest proofs run commands through the service.
use packages.laputa-doas.policy

const DOAS = p"packages/laputa-doas/doas.xsh"
const CHECK = "/usr/lib/laputa/check-password.xsh"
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
  let installed = f"permit :wheel\npermit nopass root\npermit nopass :wheel as root cmd {CHECK} args\n"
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
    Case(rules: installed, argv: [CHECK], answer: .Free),
    Case(rules: installed, argv: [CHECK, ""], answer: .Password),
    Case(rules: installed, argv: [f"/{CHECK}"], answer: .Password),
    Case(rules: installed, argv: ["check-password.xsh"], answer: .Password),
  ]
  for item in cases {
    let answer = policy.decide(policy.parse(item.rules)?, LAPUTA, ROOT, item.argv)
    assert answer == item.answer, f"{item.rules}: {item.argv.join(" ")} gives {answer}"
  }
  assert policy.decide(policy.parse(installed)?, LAPUTA, ["anne", "1001"], [CHECK]) == .Password, "a rule for root is not one for another user"
}

test test_a_line_that_is_not_understood_makes_the_whole_policy_wrong [error] {
  for line in [
    "allow :wheel", "permit", "permit nopass", "permit persist :wheel", "permit keepenv :wheel", "permit setenv { A=1 } :wheel", "permit nolog :wheel",
    "deny nopass :wheel", "permit :wheel as", "permit :wheel cmd", "permit :wheel args", "permit :wheel args -u", "permit :wheel cmd id as root",
    "permit :wheel cmd \"/bin/id\"", "permit :wheel cmd /bin/\\id", "permit :wheel other",
  ] {
    assert policy.parse(f"permit nopass root\n{line}\n") is Err(_), line
  }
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
  for name in ["unlock", "doas", "service", "request", "start", "policy", "wire"] {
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
