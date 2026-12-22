use system.container_output

let _ = container_output.publish_bundle(
  fp"{args[0]}",
  args[1],
  [{name: args[3], source: fp"{args[2]}"}],
)?
