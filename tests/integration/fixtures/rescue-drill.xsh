##! Rescue drill fixture: print the rescue QEMU drive arguments from `system.rescue`.
##! The rescue guest classifies e2fsck through the same module.
use system.rescue

proc main(operation: Str, first: Str, second: Str = "") {
  if operation == "plan" {
    let plan = rescue.rescue_plan(Path(first), Path(second))?
    let encoded = json.encode({command: plan.command})?
    print $encoded
  } else {
    fail "unknown rescue drill operation"
  }
}
