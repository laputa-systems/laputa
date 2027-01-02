use pm.remote
use pm.types

test immutable_file_publication_of_large_objects [fs, net, env, error] { |ctx|
  test.timeout(ctx, 10m)
  let root = test.temp_dir(ctx, name: "large-file-repo")?
  let url = f"file://{root}/repo"
  let source = fp"{root}/source"
  source.write(b"laputa")
  source.truncate(67108864)
  let exact = p"sources/zlib/zlib-1.3.2-5-aarch64-src.tar.bz2"
  let large = p"sources/zlib/zlib-1.3.2-6-aarch64-src.tar.bz2"
  assert remote.upload_immutable_repo_file(url, exact, source)?
  let fetched = fp"{root}/fetched"
  assert remote.try_fetch_repo_file(url, exact, fetched)? == ""
  assert fetched.read_bytes()? == source.read_bytes()?
  source.truncate(67108865)
  let _ = bytes.write_at(source, 67108864, b"a")?
  assert remote.upload_immutable_repo_file(url, large, source)?
  assert remote.try_fetch_repo_file(url, large, fetched)? == ""
  assert fetched.read_bytes()? == source.read_bytes()?
  assert ! remote.upload_immutable_repo_file(url, large, source)?
  source.truncate(67108866)
  match remote.upload_immutable_repo_file(url, large, source) {
    Ok(_) => test.fail("different size was accepted"),
    Err(problem) => assert problem == types.PmError.PackageConflict(f"immutable remote object {large} already exists with different bytes")
  }
  source.truncate(67108865)
  let _ = bytes.write_at(source, 67108864, b"b")?
  match remote.upload_immutable_repo_file(url, large, source) {
    Ok(_) => test.fail("different bytes were accepted"),
    Err(problem) => assert problem == types.PmError.PackageConflict(f"immutable remote object {large} already exists with different bytes")
  }
  assert remote.try_fetch_repo_file(url, large, fetched)? == ""
  let _ = bytes.write_at(source, 67108864, b"a")?
  assert fetched.read_bytes()? == source.read_bytes()?
}
