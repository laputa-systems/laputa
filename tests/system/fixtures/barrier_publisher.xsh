##! One publisher process of the concurrent store test: it publishes many
##! distinct keys, and every fourth one shared with the other publishers, into
##! one store at keep 1, and holds each entry until the next is published.

use system.firecracker_barrier as barrier

const KEYS = 40
const MEMORY_MIB = 1

proc publish(root: Path, kernel: Str) [fs, process, time, error] -> Result[barrier.BarrierLease, Error] {
  let wanted: barrier.BarrierInputs = {
    firecracker: "fc0",
    kernel: kernel,
    initramfs: "initramfs0",
    harness: "harness0",
    memory_mib: MEMORY_MIB,
    host_cpu: "cpu0",
    host_kernel: "kernel0",
    kvm_params: "kvm0",
  }
  if let found = barrier.barrier_lookup(root, wanted)? {
    return found
  }

  let stage = barrier.barrier_stage(root)?
  fp"{stage}/state".write(bytes.from_text("device state"))
  fp"{stage}/memory".write(bytes.zero(MEMORY_MIB * 1048576)?)
  barrier.barrier_publish(root, stage, wanted, 1)?
}

let root = fp"{args[0]}"
let writer = args[1]
var previous: barrier.BarrierLease? = null
for index in range(KEYS) {
  var kernel = f"writer-{writer}-key-{index}"
  if index % 4 == 0 {
    kernel = f"shared-key-{index}"
  }

  let held = publish(root, kernel)?
  if let before = previous {
    barrier.barrier_release(before)?
  }

  previous = held
}
