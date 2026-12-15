# Vivado (commercial FPGA flow)

`synth/run_vivado.tcl` runs out-of-context synthesis, optimisation, placement and routing of the
router and the adapter and writes utilisation and timing reports. It has not been run in the
original study (no Vivado licence was available), so treat it as untested.

```bash
vivado -mode batch -source synth/run_vivado.tcl
```

Read the `report_utilization` output for LUTs, registers, LUTRAM, BRAM and DSP, and
`report_timing_summary` for the worst slack at the clock period set in the script.
