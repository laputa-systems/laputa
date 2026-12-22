##! Run one command through cancellable.run_container: CONTAINER COMMAND...; the exit status is the command's, or 143 or 130 after a captured TERM or INT.
use infra.asterinas.cancellable

cancellable.install()?
let ready_file = env.get_or("RUNNER_READY_FILE", "")?
if ready_file != "" {
  fp"{ready_file}".write("ready\n")?
}
let status = cancellable.run_container(args[0], args[1..])?
exit status
