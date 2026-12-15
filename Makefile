# ChipletMesh: simulation, measurement and figure targets.
#   make sim         mesh test: 68 packets, directed + congestion traffic
#   make replay      D2D link test with injected bit errors and a lost word
#   make perf        one random-traffic run   (RATE=0.3 PATTERN=0 SEED=1)
#   make rtl-sweep   latency vs load on the RTL   -> results/rtl_latency_vs_load.csv (~15 min)
#   make model       build the cycle-level model
#   make model-sweep calibrated model sweeps      -> results/model_*.csv
#   make figures     Figs. 5-7 of the paper from the CSV files in results/
#   make test        everything that must pass: Icarus + Verilator, mesh and link tests
#   make lint        Verilator lint of the whole design (must exit 0)
#   make vl-sim      mesh test with Verilator   (also vl-replay, vl-perf)
#   make synth-yosys    LUT/FF counts, Xilinx 7-series mapping (needs yosys)
#   make synth-ecp5     same for Lattice ECP5, the open nextpnr target (needs yosys)
#   make synth-die      whole-die synthesis (corner and inner die)
#   make synth-depth    logic depth in LUT6 levels, register to register
#   make per-die        per-die resource table (runs synth-yosys and synth-die first)
#   make synth-vivado   out-of-context synthesis with Vivado (timing, needs Vivado; untested)
#   make check-tools    which tools are installed
#   make clean

IVERILOG ?= iverilog
VVP      ?= vvp
CC       ?= gcc
PYTHON   ?= python3
BUILD    := build

RTL := rtl/pkg_noc_defs.sv rtl/router_xy.sv rtl/ucie_d2d_adapter.sv \
       rtl/ucie_d2d_link.sv rtl/chiplet_core_stub.sv rtl/mesh_2x4_top.sv

RATE    ?= 0.3
PATTERN ?= 0
SEED    ?= 1

VERILATOR ?= verilator

# Warnings that are intentional in this code base (see docs/PORTABILITY.md):
#   UNUSEDSIGNAL/UNUSEDPARAM  documentation parameters and spare status bits
#   UNDRIVEN                  dbg_* ports are driven by the testbench through hierarchical references
#   PINCONNECTEMPTY           link_active left open on two links
#   WIDTHEXPAND               send_vc compared with an int in the core stub
#   IMPORTSTAR                package imported at file level; this form works in Icarus, Verilator and Yosys
VL_WAIVE := -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-UNDRIVEN -Wno-PINCONNECTEMPTY \
            -Wno-WIDTHEXPAND -Wno-IMPORTSTAR -Wno-DECLFILENAME -Wno-WIDTHTRUNC -Wno-CASEINCOMPLETE
VL_BUILD := $(VERILATOR) --binary --timing -j 2 -Wno-fatal $(VL_WAIVE)

.PHONY: all test lint sim replay perf perf-build vl-sim vl-replay vl-perf rtl-sweep model model-sweep figures \
        synth-vivado synth-yosys synth-ecp5 synth-die synth-depth synth-slang per-die check-tools clean
all: sim replay
test: sim replay vl-sim vl-replay
	@echo "=== all four simulations passed (Icarus and Verilator) ==="

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/sim.out: $(RTL) tb/tb_mesh_noc.sv | $(BUILD)
	$(IVERILOG) -g2012 -o $@ $(RTL) tb/tb_mesh_noc.sv

$(BUILD)/replay.out: rtl/pkg_noc_defs.sv rtl/ucie_d2d_adapter.sv tb/tb_d2d_replay.sv | $(BUILD)
	$(IVERILOG) -g2012 -o $@ rtl/pkg_noc_defs.sv rtl/ucie_d2d_adapter.sv tb/tb_d2d_replay.sv

$(BUILD)/perf.out: $(RTL) tb/tb_perf.sv | $(BUILD)
	$(IVERILOG) -g2012 -o $@ $(RTL) tb/tb_perf.sv

sim: $(BUILD)/sim.out
	$(VVP) $<

replay: $(BUILD)/replay.out
	$(VVP) $<

perf-build: $(BUILD)/perf.out

# ---- Verilator (5.x): lint and the same three testbenches -------------------
lint:
	$(VERILATOR) --lint-only -Wall $(VL_WAIVE) --top-module mesh_2x4_top $(RTL)

$(BUILD)/vl_mesh/Vtb_mesh_noc: $(RTL) tb/tb_mesh_noc.sv | $(BUILD)
	$(VL_BUILD) --top-module tb_mesh_noc -Mdir $(BUILD)/vl_mesh $(RTL) tb/tb_mesh_noc.sv

$(BUILD)/vl_replay/Vtb_d2d_replay: rtl/pkg_noc_defs.sv rtl/ucie_d2d_adapter.sv tb/tb_d2d_replay.sv | $(BUILD)
	$(VL_BUILD) --top-module tb_d2d_replay -Mdir $(BUILD)/vl_replay rtl/pkg_noc_defs.sv rtl/ucie_d2d_adapter.sv tb/tb_d2d_replay.sv

$(BUILD)/vl_perf/Vtb_perf: $(RTL) tb/tb_perf.sv | $(BUILD)
	$(VL_BUILD) --top-module tb_perf -Mdir $(BUILD)/vl_perf $(RTL) tb/tb_perf.sv

vl-sim: $(BUILD)/vl_mesh/Vtb_mesh_noc
	@$< | tee $(BUILD)/vl_mesh.log | grep -E "ALL TESTS PASSED|FAIL" ; grep -q "ALL TESTS PASSED" $(BUILD)/vl_mesh.log

vl-replay: $(BUILD)/vl_replay/Vtb_d2d_replay
	@$< | tee $(BUILD)/vl_replay.log | grep -E "REPLAY TESTS PASSED|FAIL" ; grep -q "REPLAY TESTS PASSED" $(BUILD)/vl_replay.log

vl-perf: $(BUILD)/vl_perf/Vtb_perf
	@echo "pattern,rate,seed,accepted,avg_latency,delivered_all,mesh_err,tx_dropped"
	@$< +rate=$(RATE) +pattern=$(PATTERN) +seed=$(SEED) | grep -E "^[0-9]"

perf: $(BUILD)/perf.out
	@echo "pattern,rate,seed,accepted,avg_latency,delivered_all,mesh_err,tx_dropped"
	@$(VVP) $< +rate=$(RATE) +pattern=$(PATTERN) +seed=$(SEED) | grep -v finish

rtl-sweep: $(BUILD)/perf.out
	$(PYTHON) scripts/rtl_sweep.py

$(BUILD)/noc_model: model/noc_model.c | $(BUILD)
	$(CC) -O3 -o $@ $<

model: $(BUILD)/noc_model

model-sweep: $(BUILD)/noc_model
	$(PYTHON) scripts/model_sweep.py

figures:
	$(PYTHON) scripts/plot_figures.py

synth-vivado:
	vivado -mode batch -source synth/run_vivado.tcl

synth-yosys:
	bash synth/run_yosys.sh

synth-ecp5:
	bash synth/run_yosys_ecp5.sh

synth-slang:
	bash synth/run_yosys_slang.sh

synth-die:
	bash synth/run_yosys_die.sh

synth-depth:
	bash synth/run_yosys_depth.sh

per-die: synth-yosys synth-die
	$(PYTHON) scripts/per_die_resources.py

check-tools:
	bash scripts/check_tools.sh

clean:
	rm -rf $(BUILD) *.vcd vivado*.log vivado*.jou .Xil
