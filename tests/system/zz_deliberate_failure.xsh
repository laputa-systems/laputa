##! Throwaway: proves the test check fails when a suite fails.

test test_deliberate_failure {
  assert false, "deliberate failure for the aggregator proof"
}
