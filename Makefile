PYTHON ?= python
SIM ?= auto
RTL_LINT ?= auto
XSIM_BIN ?=
XSIM_OPTION = $(if $(strip $(XSIM_BIN)),--xsim-bin "$(XSIM_BIN)",)

.DEFAULT_GOAL := help

.PHONY: help structure vectors compare lint compile unit smoke regress check clean

help:
	@$(PYTHON) -c "print('Single-Macro NPU targets:\n  structure  validate scaffold, filelist, timebase, and vector integrity\n  vectors    verify checked-in smoke vectors are reproducible\n  compare    compare the checked-in golden trace\n  lint       run structural and available external RTL lint\n  compile    compile and elaborate RTL tests without running them\n  unit       run quantization and Macro DOT boundary tests\n  smoke      run host and descriptor-to-interrupt smoke tests\n  regress    run all available checks; SIM=auto|xsim|iverilog|verilator|vcs|none\n  check      alias for regress\n  clean      remove generated build output\n\nOptional XSIM override: XSIM_BIN=<Vivado>/bin')"

structure:
	$(PYTHON) scripts/check_structure.py

vectors:
	$(PYTHON) scripts/gen_smoke_vectors.py --check

compare:
	$(PYTHON) scripts/compare_trace.py --expected vectors/golden/smoke_trace.csv --actual vectors/golden/smoke_trace.csv

lint: structure
	$(PYTHON) scripts/lint_rtl.py --tool $(RTL_LINT)

compile:
	$(PYTHON) scripts/run_regression.py --suite compile --sim $(SIM) $(XSIM_OPTION)

unit:
	$(PYTHON) scripts/run_regression.py --suite unit --sim $(SIM) $(XSIM_OPTION)

smoke:
	$(PYTHON) scripts/run_regression.py --suite smoke --sim $(SIM) $(XSIM_OPTION)

regress:
	$(PYTHON) scripts/run_regression.py --suite all --sim $(SIM) $(XSIM_OPTION)

check: regress

clean:
	$(PYTHON) -c "import shutil; shutil.rmtree('build', ignore_errors=True)"
