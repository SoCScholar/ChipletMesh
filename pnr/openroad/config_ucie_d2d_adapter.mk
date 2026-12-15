# OpenROAD-flow-scripts design configuration: ucie_d2d_adapter on the IHP SG13G2 platform.
# UNTESTED: written from the ORFS conventions, not run in the original study.
# Layout in the ORFS checkout:
#   flow/designs/ihp-sg13g2/chipletmesh_adapter/{config.mk,constraint.sdc}
#   flow/designs/src/chipletmesh_adapter/{pkg_noc_defs.sv,ucie_d2d_adapter_q.sv}
export DESIGN_NICKNAME = chipletmesh_adapter
export DESIGN_NAME     = ucie_d2d_adapter
export PLATFORM        = ihp-sg13g2

# The package file must come first. *_q.sv are the package-qualified copies that
# `bash synth/qualify.sh` writes to build/synth/ (needed by Yosys's own reader).
export VERILOG_FILES = $(DESIGN_HOME)/src/$(DESIGN_NICKNAME)/pkg_noc_defs.sv \
                       $(DESIGN_HOME)/src/$(DESIGN_NICKNAME)/ucie_d2d_adapter_q.sv
export SDC_FILE      = $(DESIGN_HOME)/$(PLATFORM)/$(DESIGN_NICKNAME)/constraint.sdc

# Starting points; raise utilization once the design routes cleanly.
export CORE_UTILIZATION       = 35
export PLACE_DENSITY_LB_ADDON = 0.20
export TNS_END_PERCENT        = 100
