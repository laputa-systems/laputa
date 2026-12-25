# xinit

`xinit` is a pure XSH init and service supervisor script, Laputa's PID 1. The
`xinit` package installs `xinit.xsh` as `/usr/bin/xinit` with `/init` linking
to it.

## Commands

```sh
xinit [INITTAB] [--respawn-delay-ms N] [--launch-limit N]
xinit boot [TARGET]
xinit scan [SERVICE|TARGET]
xinit <start|up|stop|down|restart|reload|status|supervise> SERVICE
xinit logs [-f] [-n LINES] [--since DURATION] [-t] SERVICE
xinit start --if-owner TOKEN SERVICE
xinit stop --owner TOKEN SERVICE
xinit list
xinit graph [SERVICE|TARGET]
xinit check [SERVICE|PATH]
xinit inspect SERVICE
xinit start-plan SERVICE
xinit help
```

See the [init contract](docs/INIT.md) for configuration and
[supervision model](docs/SUPERVISION.md) for scanner design.
Developer checks are covered in [testing](../docs/TESTING.md).
