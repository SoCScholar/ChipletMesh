# Timing constraints for out-of-context place and route of one ChipletMesh block.
# Sweep CLK_PERIOD_NS (for example 6, 8, 10, 12, 16) and note where timing closes.
set CLK_PERIOD_NS 10.0
create_clock -name clk -period $CLK_PERIOD_NS [get_ports clk]
# Inputs arrive and outputs are needed with 20 % of the cycle budget, so the block's own
# logic is judged against the rest of the cycle. rst_n is asynchronous.
set_input_delay  [expr 0.2 * $CLK_PERIOD_NS] -clock clk [all_inputs -no_clocks]
set_output_delay [expr 0.2 * $CLK_PERIOD_NS] -clock clk [all_outputs]
set_false_path -from [get_ports rst_n]
