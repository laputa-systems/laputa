use packages.musl.proof as musl

test libc_members_are_source_relative [error] { |_ctx|
  musl.check_libc_members("src_aio_aio.lo\narch_x86_64_crt_arch.lo\n")?
  for listing in ["", "src_aio_aio.lo\n_tmp_.tmpWXq73d_source_src_aio_aio.lo\n", "src_aio/aio.lo"] {
    match musl.check_libc_members(listing) {
      Ok(_) => { assert false, f"accepted unstable archive members: {listing}" }
      Err(_) => {}
    }
  }
}
