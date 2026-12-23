#!/bin/xsh
unix.exec(process.command_argv(p"/usr/bin/tinyland", ["tinyland", "--seat", "--desktop", "/etc/tinyland/desktop.conf", "--", "/usr/bin/ghostty-custom"]))
