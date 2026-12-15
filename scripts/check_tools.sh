#!/usr/bin/env bash
# Print which tools are installed. Required tools for simulation: iverilog+vvp, verilator, gcc, python3.
# Everything else is optional and only needed for the stage named next to it.
ok=0
chk () {  # name, version command, required(1/0), purpose
  if command -v "$1" >/dev/null 2>&1; then
    printf "  [ok]      %-14s %s\n" "$1" "$(eval "$2" 2>&1 | head -1)"
  else
    if [ "$3" = 1 ]; then printf "  [MISSING] %-14s needed for: %s\n" "$1" "$4"; ok=1
    else printf "  [absent]  %-14s optional, for: %s\n" "$1" "$4"; fi
  fi
}
echo "Required"
chk iverilog "iverilog -V"        1 "Icarus simulation (make sim, replay, perf)"
chk vvp      "vvp -V"             1 "Icarus simulation"
chk verilator "verilator --version" 1 "Verilator lint and simulation (needs 5.x for --binary --timing)"
chk gcc      "gcc --version"      1 "the C model (make model)"
chk python3  "python3 --version"  1 "sweeps and figures (pandas, matplotlib)"
chk make     "make --version"     1 "the Makefile"
echo "Synthesis (open source)"
chk yosys    "yosys -V"           0 "make synth-yosys, synth-ecp5, per-die"
echo "Place and route (open source; not run in the original study)"
chk nextpnr-ecp5 "nextpnr-ecp5 --version" 0 "FPGA place and route (ECP5), see docs/PPA_AND_PNR.md"
chk openroad "openroad -version"  0 "ASIC place and route (OpenROAD / OpenLane / ORFS)"
chk sta      "sta -version"       0 "static timing analysis (OpenSTA)"
echo "Viewing and other"
chk gtkwave  "gtkwave --version"  0 "waveforms"
chk rsvg-convert "rsvg-convert --version" 0 "rendering docs/*.svg to PNG"
echo "Commercial (optional)"
chk vivado   "vivado -version"    0 "make synth-vivado (untested here)"
python3 - <<'PY'
for m in ("pandas", "matplotlib", "numpy"):
    try:
        __import__(m); print(f"  [ok]      python: {m}")
    except ImportError:
        print(f"  [absent]  python: {m}   (pip install {m})")
PY
exit $ok
