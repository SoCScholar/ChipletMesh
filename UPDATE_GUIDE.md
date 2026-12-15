# Updating github.com/SoCScholar/ChipletMesh from v5 to v7

Files that CHANGED (replace them):
  .github/workflows/ci.yml
  Makefile
  README.md
  rtl/chiplet_core_stub.sv
  rtl/pkg_noc_defs.sv
  rtl/router_xy.sv
  tb/tb_mesh_noc.sv
  .gitignore

Files that are NEW (add them):
  formal/            (README.md, run_formal.sh, run_all.sh, mutant_check.sh)
  scripts/local_depth_sweep.py
  synth/run_yosys_local_depth.sh
  results/local_depth_sweep.csv
  CHANGELOG.md  CONTRIBUTING.md
  docs/LICENSE_CHOICE.md
  .github/PULL_REQUEST_TEMPLATE.md  .github/ISSUE_TEMPLATE/bug_report.md  .github/ISSUE_TEMPLATE/question.md

Not added on purpose: LICENSE (choose one after checking HM's rights; then update CITATION.cff).

Simplest way, from a terminal:
  git clone https://github.com/SoCScholar/ChipletMesh.git
  cd ChipletMesh
  # unzip ChipletMesh_repo_v7.zip somewhere else, then copy everything over the clone:
  cp -r /path/to/unzipped/ChipletMesh/. .
  git status                      # review: only the files above should show up
  make test && make test-variants # optional local check (needs Icarus Verilog and Verilator)
  git add -A
  git commit -m "Add formal router proofs, per-port FIFO depth, mesh variants test, CI and docs (v0.2.0)"
  git push

Or in the GitHub web page: Add file > Upload files, drag the files above, commit.
