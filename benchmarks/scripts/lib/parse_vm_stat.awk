# Parse `vm_stat` output into key=value lines (counts in pages, page size in bytes).
# Missing fields are printed as NA. POSIX awk (BSD awk / mawk / gawk).
function num(s) { gsub(/[^0-9]/, "", s); return s }
/page size of/            { for (i = 1; i <= NF; i++) if ($i == "of") ps = num($(i + 1)) }
/^Pages free:/            { free = num($NF) }
/^Pages active:/          { act = num($NF) }
/^Pages inactive:/        { inact = num($NF) }
/^Pages speculative:/     { spec = num($NF) }
/^Pages wired down:/      { wired = num($NF) }
/^Pages purgeable:/       { purg = num($NF) }
/^Pages occupied by compressor:/ { comp = num($NF) }
/^Pages stored in compressor:/   { stored = num($NF) }
/^Swapins:/               { si = num($NF) }
/^Swapouts:/              { so = num($NF) }
/^Pageins:/               { pin = num($NF) }
/^Pageouts:/              { pout = num($NF) }
function out(k, v) { printf "%s=%s\n", k, (v == "" ? "NA" : v) }
END {
  out("page_size_bytes", ps); out("free_pages", free); out("active_pages", act)
  out("inactive_pages", inact); out("speculative_pages", spec); out("wired_pages", wired)
  out("purgeable_pages", purg); out("compressor_occupied_pages", comp); out("compressor_stored_pages", stored)
  out("swapins_total", si); out("swapouts_total", so); out("pageins_total", pin); out("pageouts_total", pout)
}
