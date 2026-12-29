#!/bin/xsh
unix.exec(process.command_argv(p"/usr/bin/tinyland", ["tinyland", "--seat", "--desktop", "/usr/share/tinyland/desktop.conf", "--desktop", "/etc/tinyland/desktop.conf", "--", "/usr/bin/ghostty-custom"]))
