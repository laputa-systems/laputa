##! Host activation operations for the G2 lifecycle drill, run under the xsh
##! the drill qualifies.
use system.activation
use system.build
use system.launcher
use system.qemu
use system.types
use profiles.qemu-maintained as maintained

proc receipt(id: Str, digest: Str) -> activation.GenerationReceipt {
  {id: id, kernel: "boot/vmlinuz", root_digest: digest}
}

proc summary(record: activation.ActivationRecord) -> Record {
  {
    current: record.current.id,
    fallback: record.fallback.id,
    pending: if record.pending == null { null } else { record.pending.id },
    attempts: record.boot_attempts,
    serial: record.boot_serial,
    max_attempts: record.max_boot_attempts,
    last: record.last_operation,
    failure: if record.failure == null { null } else { {id: record.failure.generation.id, digest: record.failure.generation.root_digest, attempts: record.failure.attempts} },
    policy_revision: record.admission_policy.revision,
    policy_ids: [image.generation.id for image in record.admission_policy.images],
  }
}

proc main(...argv: List[Str]) [fs, process, env, time, error] {
  let operation = argv[0]
  let state = Path(argv[1])
  if operation == "install" {
    state.mkdir()
    let digest = argv[2]
    let admitted = activation.activation_publish_image(state, receipt("a", digest), Path(argv[3]), Path(argv[4]), activation.ACTIVATION_STATE_FORMAT)?
    activation.activation_install(state, receipt("a", digest), {revision: 1, images: [admitted]})?
    print json.encode(summary(activation.activation_status(state)?))?
  } else if operation == "stage" {
    let id = argv[2]
    let digest = argv[3]
    let record = activation.activation_status(state)?
    let admitted = activation.activation_publish_image(state, receipt(id, digest), Path(argv[4]), Path(argv[5]), activation.ACTIVATION_STATE_FORMAT)?
    activation.activation_update_policy(state, {revision: record.admission_policy.revision + 1, images: record.admission_policy.images + [admitted]})?
    activation.activation_stage(state, receipt(id, digest))?
    print json.encode(summary(activation.activation_status(state)?))?
  } else if operation == "status" {
    print json.encode(summary(activation.activation_status(state)?))?
  } else if operation == "argv" {
    let outputs_root = Path(argv[2])
    let target = qemu.host_qemu_target()?
    let config = qemu.qemu_config(target)?
    let outputs = build.outputs(outputs_root)
    print json.encode({argv: qemu.boot_command_argv(config, maintained.profile, outputs, types.Test, state)?})?
  } else if operation == "argv-plain" {
    let outputs_root = Path(argv[2])
    let target = qemu.host_qemu_target()?
    let config = qemu.qemu_config(target)?
    let outputs = build.outputs(outputs_root)
    print json.encode({argv: qemu.boot_command_argv(config, maintained.profile, outputs, types.Test, null)?})?
  } else if operation == "confirm" {
    let report = json.read(Path(argv[2]))?.require(activation.GuestHealthReport)?
    var critical: List[Str] = []
    for name in argv[3].split(",") {
      if name != "" {
        critical += [name]
      }
    }
    activation.activation_confirm_guest_health(state, report, {profile: argv[4], critical_services: critical})?
    print json.encode(summary(activation.activation_status(state)?))?
  } else if operation == "verify" {
    let image = activation.activation_verify_image(state, receipt(argv[2], argv[3]))?
    print json.encode({id: image.id, kernel: image.kernel_file.display(), disk: image.disk_file.display()})?
  } else if operation == "restage" {
    activation.activation_stage(state, receipt(argv[2], argv[3]))?
    print json.encode(summary(activation.activation_status(state)?))?
  } else {
    fail "unknown host driver operation"
  }
}
main(@args)?
