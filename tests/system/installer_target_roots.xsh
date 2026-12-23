use installer.package_roots_host

test test_installer_root_carries_the_filesystem_tools_and_no_target_system {
  let roots = package_roots_host.installer_roots()

  assert "e2fsprogs" in roots
  assert "xfsprogs" in roots
  assert "laputa-fs" in roots
  assert "linux" not in roots
  assert "oxish" not in roots
}
