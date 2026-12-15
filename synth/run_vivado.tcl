# Out-of-context synthesis of the router and the D2D adapter with Vivado.
#   vivado -mode batch -source synth/run_vivado.tcl            (run from the repository root)
# Results: synth/reports/<module>_utilization.rpt and <module>_timing.rpt
#
# Why not the whole mesh: in mesh_2x4_top the core stubs are driven by debug
# arrays that only the testbench writes. Synthesis sees them as constant and
# removes the traffic sources, so a whole-mesh number would be meaningless.
# Synthesize the router and the adapter, then multiply (8 routers, 20 adapters).
#
# Change PART to your FPGA. The clock period only sets the timing target;
# read the achieved fmax from the worst negative slack in the timing report.

set PART   xc7a200tsbg484-1
set PERIOD 4.0
set RTL {rtl/pkg_noc_defs.sv rtl/router_xy.sv rtl/ucie_d2d_adapter.sv}
file mkdir synth/reports

foreach top {router_xy ucie_d2d_adapter} {
    create_project -in_memory -part $PART
    read_verilog -sv $RTL
    synth_design -top $top -part $PART -mode out_of_context
    create_clock -name clk -period $PERIOD [get_ports clk]
    report_utilization    -file synth/reports/${top}_utilization.rpt
    report_timing_summary -file synth/reports/${top}_timing.rpt
    close_project
}
puts "Reports written to synth/reports/"
