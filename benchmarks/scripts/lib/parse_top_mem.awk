# Parse `top -l 1 -stats pid,mem` lines into "pid<TAB>MB". Unparseable rows -> "pid<TAB>NA".
# MEM values look like 1234K, 56M, 2G, 512B, optionally suffixed with + or -.
$1 ~ /^[0-9]+$/ && NF >= 2 {
  v = $2; sub(/[+-]$/, "", v); u = substr(v, length(v)); n = substr(v, 1, length(v) - 1)
  if (n !~ /^[0-9.]+$/) { printf "%s\tNA\n", $1; next }
  if (u == "K") m = n / 1024; else if (u == "M") m = n; else if (u == "G") m = n * 1024; else if (u == "B") m = n / 1048576; else { printf "%s\tNA\n", $1; next }
  printf "%s\t%.3f\n", $1, m
}
