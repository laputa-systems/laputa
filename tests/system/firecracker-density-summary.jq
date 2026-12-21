# Per (N, arm) summary of the rows firecracker_restore_density writes:
#   jaq -s -c -f tests/system/firecracker-density-summary.jq "$LAPUTA_FC_DENSITY_OUT"
# Percentiles are over every guest of every round; other columns are medians of the per-cell values.

def pct(p): sort | if length==0 then null else .[((length-1)*p)|floor] end;
def p95: sort | if length==0 then null else .[(((length-1)*0.95)|ceil)] end;
def med: sort | if length==0 then null else .[(length-1)/2|floor] end;
[ .[] | select(.arm != null) ]
| group_by([.n,.arm]) | map(
 { n: .[0].n, arm: .[0].arm, rounds: length,
   ready_p50: ([.[].ready_ms[]] | pct(0.5)), ready_p95: ([.[].ready_ms[]] | p95),
   done_p50: ([.[].done_ms[]] | pct(0.5)), done_p95: ([.[].done_ms[]] | p95),
   launch_med: ([.[].launch_total_ms] | med),
   makespan_med: ([.[].makespan_ms] | med),
   pss_mib_med: ([.[].procs.pss_kib/1024] | med), anon_mib_med: ([.[].procs.rss_anon_kib/1024] | med),
   cg_growth_mib_med: ([.[] | (.peak.cg_current_bytes-.pre.cg_current_bytes)/1048576] | med),
   cpu_s_med: ([.[].procs.cpu_ms/1000] | med),
   minflt_med: ([.[].procs.minflt] | med), majflt_med: ([.[].procs.majflt] | med),
   cache_growth_mib_med: ([.[] | (.peak.cg_file_bytes-.pre.cg_file_bytes)/1048576] | med),
   read_mib_med: ([.[] | (.post.cg_read_bytes-.pre.cg_read_bytes)/1048576] | med),
   vm_pgpgin_mib_med: ([.[] | (.post.vm_pgpgin_kib-.pre.vm_pgpgin_kib)/1024] | med),
   teardown_ms_med: ([.[].teardown_ms] | med),
   load1_min: ([.[].load1] | min), load1_max: ([.[].load1] | max),
   avail_gib_min: ([.[].pre.mem_available_mib/1024] | min)
 })
