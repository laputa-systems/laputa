#!/bin/xsh
##! Report package, file, logical, allocated and shared bytes for built profile images.
use installer.host
use system.image as system_image
use system.size_census

proc main(...argv: List[Str]) [fs, process, env, error] {
  let profiles = if argv.is_empty() { ["qemu-maintained", "qemu-workstation"] } else { argv }
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let scratch = fs.tempdir()?
  let work = scratch.host_path()?
  var reports: List[size_census.Report] = []
  for profile in profiles {
    let disk = fp"{root}/target/laputa/{profile}/current/disk.img"
    guard disk.exists()? and disk.is_file()? else {
      fail f"profile bundle {profile} is missing: {disk}; run make installer-profile INSTALLER_PROFILE={profile} first"
    }
    let image = work / f"{profile}.ext4"
    let _ = system_image.extract_root_partition(disk, image)?
    let report = size_census.measure(image)?
    image.remove()
    print f"profile {report.profile} ({report.target}) logical={report.logical_bytes} allocated={report.allocated_bytes} file_bytes={report.file_bytes} file_allocated={report.file_allocated_bytes} filesystem_overhead={report.filesystem_overhead_bytes} duplicate_bytes={report.duplicate_bytes} files={report.files.len()} packages={report.packages.len()}"
    for package in report.packages |> sort-by 0 - .bytes |> take(20) {
      print f"  package={package.name} bytes={package.bytes} files={package.files}"
    }
    for file in report.files |> sort-by 0 - .bytes |> take(20) {
      print f"  file={file.path} package={file.package} bytes={file.bytes} allocated={file.allocated_bytes}"
    }
    reports += [report]
  }
  for index in range(1, reports.len()) {
    let shared = size_census.shared_bytes(reports[0], reports[index])
    print f"shared {reports[0].profile}+{reports[index].profile} files={shared.files} file_bytes={shared.file_bytes} file_allocated={shared.file_allocated_bytes}"
  }
}
