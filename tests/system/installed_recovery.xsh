use system.installed_state_proof as recovery

# Synthetic v5 superblock with a log in the second allocation group.
proc header(logstart: Int = 1034, logblocks: Int = 16, agcount: Int = 4, block: Int = 4096, aglog: Int = 10, blocks: Int = 4096, agblocks: Int = 1024) -> Result[Bytes, Error] {
  bytes.concat([
    b"XFSB", bytes.pack_be(block, 4)?, bytes.pack_be(blocks, 8)?, bytes.zero(32)?,
    bytes.pack_be(logstart, 8)?, bytes.zero(28)?, bytes.pack_be(agblocks, 4)?,
    bytes.pack_be(agcount, 4)?, bytes.zero(4)?, bytes.pack_be(logblocks, 4)?,
    bytes.pack_be(5, 2)?, bytes.pack_be(512, 2)?, bytes.zero(16)?,
    bytes.from_ints([12, 9, 9, 3, aglog])?, bytes.zero(387)?,
  ])
}

test test_recovery_ranges_follow_xfs_geometry [error] {
  let parsed = recovery.recovery_geometry(header()?, 4096 * 4096)?
  assert parsed.log_offset == 1034 * 4096
  assert parsed.log_length == 16 * 4096
  assert recovery.recovery_fault_range(parsed, .PrimarySuperblock) == {offset: 0, length: 512}
  assert recovery.recovery_fault_range(parsed, .AllocationGroupInode) == {offset: 1024, length: 512}
  assert recovery.recovery_fault_range(parsed, .InternalLog) == {offset: 1034 * 4096, length: 16 * 4096}
  # XFS encodes AG numbers in a power-of-two field even when an AG is shorter.
  let short_ag = recovery.recovery_geometry(header(blocks: 4000, agblocks: 1000)?, 4000 * 4096)?
  assert short_ag.log_offset == 1010 * 4096
}

test test_recovery_rejects_untrusted_geometry [error] {
  assert recovery.recovery_geometry(b"XFSB", 4096 * 4096) is Err(_)
  assert recovery.recovery_geometry(header()?, 4096 * 4095) is Err(_)
  assert recovery.recovery_geometry(header(logstart: 0)?, 4096 * 4096) is Err(_)
  assert recovery.recovery_geometry(header(logstart: 1023, logblocks: 2)?, 4096 * 4096) is Err(_)
  assert recovery.recovery_geometry(header(agcount: 3)?, 4096 * 4096) is Err(_)
  assert recovery.recovery_geometry(header(block: 8192)?, 4096 * 4096) is Err(_)
  assert recovery.recovery_geometry(header(aglog: 9)?, 4096 * 4096) is Err(_)
}
