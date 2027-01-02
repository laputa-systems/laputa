# Gluon Charter

**Replace the build tools. Keep the build meaning.**

Gluon gives the fleet a Rust implementation of Meson and Ninja interfaces that existing projects can use. It makes native software buildable inside our controlled environment without forcing every upstream to rewrite its build definitions.

- **Own build semantics, not dependency provisioning.** Buildlib owns inputs and fleet task orchestration. Gluon owns configure, graph execution, introspection and rebuild behavior at the Meson/Ninja boundary. Don't grow a second build language or a fleet-specific dialect just to make a fixture pass.
- **Compatibility includes the second build.** Compare installed outputs and failures, no-op behavior, header changes, and graph changes against pinned references. Fail clearly on unsupported semantics. A new executable that compiles on the first run and silently misses the next rebuild is worse than a refusal.
- **Use independent evidence.** Keep Meson and Ninja as references; use Muon where it can diagnose a disagreement. Don't turn a useful extra oracle into a required runtime dependency. Optimize on real consumer journeys only after the result matches.

Gluon serves the [Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md); the [roadmap](roadmap.md) tracks the compatibility work.
