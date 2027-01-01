# Scoped lint observation

With the pinned `xsht` and the module path specified for this work,
`xsht lint tests/system/graphics_closure.xsh` exits 1. All reported diagnostics
are `lint.unused-export` in imported existing PM and system modules, not in the
new test: `pm/catalog.xsh`, `pm/graph.xsh`, `pm/policy.xsh`, `pm/recipe.xsh`,
`pm/types.xsh`, `pm/util.xsh`, `system/profile.xsh` and `system/types.xsh`.
The single-entry lint walk cannot establish usage from other entries and dynamic
recipe loads. No exports were removed or suppressed. `xsht lint --fix --only
exact tests/system/graphics_closure.xsh` exits 0, and the required pinned check
and focused tests are recorded separately in the handoff.
