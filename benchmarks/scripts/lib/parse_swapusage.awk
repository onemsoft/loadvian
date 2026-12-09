# Parse `sysctl vm.swapusage` ("total = 15360.00M  used = 14673.31M  free = 686.69M ...") into MB.
function mb(v,   u, n) { u = substr(v, length(v)); n = substr(v, 1, length(v) - 1)
  if (n !~ /^[0-9.]+$/) return "NA"
  if (u == "M") return n; if (u == "G") return n * 1024; if (u == "K") return n / 1024; return "NA" }
{ for (i = 1; i < NF; i++) { if ($i == "total") t = mb($(i + 2)); if ($i == "used") u = mb($(i + 2)); if ($i == "free") f = mb($(i + 2)) } }
END { printf "swap_total_mb=%s\nswap_used_mb=%s\nswap_free_mb=%s\n", (t == "" ? "NA" : t), (u == "" ? "NA" : u), (f == "" ? "NA" : f) }
