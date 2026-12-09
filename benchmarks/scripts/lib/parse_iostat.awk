# Parse the LAST data line of `iostat -C -d -c 2 -w <s>` (macOS) into disk throughput and CPU split.
# Header example:            disk0       cpu    load average
#                    KB/t  tps  MB/s  us sy id   1m   5m   15m
# Only the first disk triplet is reported; multi-disk hosts are flagged.
/^[ \t]*KB\/t/ { ndisk = 0; for (i = 1; i <= NF; i++) if ($i == "KB/t") ndisk++; next }
/^[ \t]*[0-9.]+[ \t]/ { last = $0 }
END {
  if (last == "" || ndisk == 0) { print "disk_mb_s=NA\ndisk_tps=NA\ncpu_user_pct=NA\ncpu_sys_pct=NA\ncpu_idle_pct=NA\ndisk_count=NA"; exit }
  n = split(last, f, /[ \t]+/); off = (f[1] == "") ? 1 : 0
  # disk triplets first, then us sy id, then 3 load averages
  base = off + ndisk * 3
  printf "disk_tps=%s\ndisk_mb_s=%s\n", f[off + 2], f[off + 3]
  printf "cpu_user_pct=%s\ncpu_sys_pct=%s\ncpu_idle_pct=%s\ndisk_count=%s\n", f[base + 1], f[base + 2], f[base + 3], ndisk
}
