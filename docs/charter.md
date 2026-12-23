# Laputa Charter

**Make the whole system scriptable. Make a bad change cheap to undo.**

Laputa is the distribution where the stack has to work as one system. A person or an agent should be able to inspect a running installation, change it through XSH, and know what happened without scraping a terminal or nursing a daemon. The desktop and real applications are part of the proof.

**[The north star](https://github.com/laputa-systems/stuff/blob/main/docs/north-star.md):** a kernel, a small set of native programs, and one typed XSH source tree that builds, configures, runs, updates and repairs the system. XSH replaces glue, not products. A running system can build its own successor and safely switch to it.

- **Own the system lifecycle.** Give package, image, and service operations typed plans and results with a clear owner. Keep inputs pinned and changes inspectable. Don't add another daemon, database, or package path just to paper over a missing operation in the existing one. Core system capabilities are reachable through typed XSH operations, not by reading output meant for people.
- **Build one safe change loop.** Preview in a disposable guest; promote the same tested generation; recover without relying on the broken guest. Measure the time until the system is healthy and reachable again. A faster reboot that strands the operator isn't a win.
- **Make components earn their place.** Fix defects in the owning layer rather than patching every recipe or working around kernel behavior in userspace. Replace a dependency only when the real workload holds up and we can retire the old path. Use Linux as a working reference while proving the same workloads on Asterinas; a compiler or libc experiment doesn't get to stop the distribution.

Read the [roadmap](roadmap.md) for active scope and acceptance. This is Laputa's part of the [Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md).
