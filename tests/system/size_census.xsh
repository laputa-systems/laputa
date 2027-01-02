##! The size census counts shared content once even when files are duplicated.
use system.size_census as census

proc report(profile: Str, files: List[census.FileSize]) -> census.Report {
  census.Report(profile:, target: "x86_64-linux-musl", logical_bytes: 0, allocated_bytes: 0, file_bytes: 0, file_allocated_bytes: 0, filesystem_overhead_bytes: 0, duplicate_bytes: 0, packages: [], files:)
}

test test_shared_bytes_counts_each_digest_once_using_left_allocation [error] {
  let first: census.FileSize = {path: "/a", package: "a", bytes: 7, allocated_bytes: 4096, sha256: "a"}
  let duplicate: census.FileSize = {path: "/b", package: "b", bytes: 7, allocated_bytes: 8192, sha256: "a"}
  let other: census.FileSize = {path: "/c", package: "c", bytes: 3, allocated_bytes: 4096, sha256: "c"}
  let left = report("server", [first, duplicate, other])
  let right = report("desktop", [{...duplicate, allocated_bytes: 0}, first])
  let shared = census.shared_bytes(left, right)
  assert shared.files == 1 and shared.file_bytes == 7 and shared.file_allocated_bytes == 4096
  assert census.shared_bytes(left, report("empty", [])).files == 0
  assert census.shared_bytes(right, left).file_allocated_bytes == 0
}
