# ChipletMesh: simulation, measurement and figure targets.
#   make sim         mesh test: 68 packets, directed + congestion traffic
#   make replay      D2D link test with injected bit errors and a lost word
#   make perf        one random-traffic run   (RATE=0.3 PATTERN=0 SEED=1)
#   make rtl-sweep   latency vs load on the RTL, 5 seeds per point -> results/rtl_latency_vs_load.csv
#   make delay-sweep saturation throughput vs added link delay and FIFO depth on the RTL
#                    -> results/rtl_delay_sweep.csv   (DELAY_ARGS=--quick for a short run)
#   make sim-neg     mesh test with a deliberately wrong scoreboard entry; must FAIL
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
       rtl/ucie_d2d_link.sv rtl/chiplet_core_stub.sv rtl/mesh_top.sv

FORMAL_DEPTH ?= 20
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

.PHONY: all test test-variants formal formal-mutant sim-neg vl-perf-build delay-sweep workloads alloc-mesh synth-alloc mutation lint sim replay perf perf-build vl-sim vl-replay vl-perf rtl-sweep model model-sweep figures \
        synth-vivado synth-yosys synth-ecp5 synth-die synth-depth synth-slang per-die check-tools clean
all: sim replay
test: sim replay vl-sim vl-replay sim-neg
	@echo "=== all four simulations passed (Icarus and Verilator), scoreboard self-check passed ==="

# The scoreboard must catch a deliberately corrupted expectation.
sim-neg: $(BUILD)/sim.out
	@$(VVP) $< +inject_fault > $(BUILD)/sim_neg.log; \
	  if grep -q "TEST(S) FAILED" $(BUILD)/sim_neg.log && grep -q "FAIL.*scoreboard" $(BUILD)/sim_neg.log; \
	  then echo "scoreboard self-check: the injected fault was caught (expected)"; \
	  else echo "scoreboard self-check FAILED: the injected fault was NOT caught"; exit 1; fi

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
	$(VERILATOR) --lint-only -Wall $(VL_WAIVE) --top-module mesh_top $(RTL)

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

vl-perf-build: $(BUILD)/vl_perf/Vtb_perf

mutation:
	bash scripts/mutation_runs.sh

# The directed mesh test (scoreboard on every packet) at both mesh sizes and both allocators.
test-variants: | $(BUILD)
	@for cfg in "4 2 0 4 4" "4 2 1 4 4" "4 4 0 4 4" "4 4 1 4 4" "4 2 0 4 2" "4 2 1 8 2" "4 4 0 8 2" "4 2 0 2 2"; do set -- $$cfg; \
	  t=$$1x$$2_a$$3_d$$4_l$$5; \
	  $(IVERILOG) -g2012 -DMESH_X_DEF=$$1 -DMESH_Y_DEF=$$2 -DALLOC_PAR_DEF=$$3 -DVC_DEPTH_DEF=$$4 -DVC_DEPTH_LOCAL_DEF=$$5 -o $(BUILD)/var.out $(RTL) tb/tb_mesh_noc.sv || exit 1; \
	  $(VVP) $(BUILD)/var.out > $(BUILD)/var_$$t.log; \
	  if grep -q "ALL TESTS PASSED" $(BUILD)/var_$$t.log; then \
	    echo "PASS  mesh $$1x$$2, allocator $$3, mesh-port depth $$4, local-port depth $$5: $$(grep -o 'ALL TESTS PASSED ([0-9]* packets sent)' $(BUILD)/var_$$t.log)"; \
	  else echo "FAIL  mesh $$1x$$2, allocator $$3, depths $$4/$$5 (see $(BUILD)/var_$$t.log)"; exit 1; fi; \
	done

# Bounded model check of the router (Yosys + yosys-smtbmc + z3). See formal/README.md.
formal:
	bash formal/run_all.sh

formal-mutant:
	bash formal/mutant_check.sh

alloc-mesh:
	$(PYTHON) scripts/alloc_mesh_sweep.py $(AM_ARGS)

synth-alloc:
	bash synth/run_yosys_alloc.sh

workloads:
	$(PYTHON) scripts/workload_sweep.py $(WL_ARGS)

rtl-sweep: $(BUILD)/vl_perf/Vtb_perf
	$(PYTHON) scripts/rtl_sweep.py

delay-sweep:
	$(PYTHON) scripts/rtl_delay_sweep.py $(DELAY_ARGS)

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
