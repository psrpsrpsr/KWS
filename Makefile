PYTHON ?= python
SIM ?= auto
RTL_LINT ?= auto
XSIM_BIN ?=
V1_IMPL ?= fpga
XSIM_OPTION = $(if $(strip $(XSIM_BIN)),--xsim-bin "$(XSIM_BIN)",)
ABI2_LOGITS_FIXTURE ?= build/w8a8_rtl_logits_fixture_100
ABI2_LOGITS_REPORT ?= build/abi2_rtl_logits_100_report.json
ABI2_LOGITS_SAMPLE_START ?= 0
ABI2_LOGITS_SAMPLE_COUNT ?= 100
ABI2_LOGITS_REFERENCE_BATCH_SIZE ?= 64
ABI2_LOGITS_SIMULATION_BATCH_SIZE ?= 50
ABI2_LOGITS_FIXTURE_MODE ?=
ABI2_W8A8_IMAGE ?= build/w8a8_program/model_image.bin
ABI2_W8A8_MANIFEST ?= build/w8a8_program/manifest.json
KWS_AUDIO_REFERENCE_ROOT ?=
KWS_QAT_CHECKPOINT ?=
KWS_SOURCE_CHECKPOINT ?=
KWS_DATA_ROOT ?=
KWS_DATASET_VERSION ?= 1
KWS_DATASET_SEED ?= 0

.DEFAULT_GOAL := help

# Current product entry points. Historical compile/unit targets below retain
# their original generation-specific meaning; they are not V3 acceptance.
V3_GCC ?= gcc
V3_CHECK_OUT ?= build/kws_v3/manual_checks
.PHONY: v3-check v3-feature v3-soc
v3-check:
	$(PYTHON) -B scripts/check_kws_v3.py --out "$(V3_CHECK_OUT)" --gcc "$(V3_GCC)"
v3-feature:
	$(PYTHON) -B scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/full_files.f --top kws_npu_stream_tb --seed 1028 $(XSIM_OPTION)
v3-soc:
	$(PYTHON) -B scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/soc_str1_system_files.f --fixture build/kws_v3/stream_pcm_r2 --top soc_str1_system_tb --scenarios tb/v1/soc/v3_scenarios.json --seed 1028 --timeout 5400 --define XSIM --include-dir soc/pulp_npu_v2/rtl/axi/include --include-dir soc/pulp_npu_v2/rtl/common_cells/include --include-dir soc/pulp_npu_v2/rtl/uvm_1_2 $(XSIM_OPTION)

.PHONY: help structure vectors compare lint compile unit smoke regress check v1-image v1-image-check v1-compile v1-unit abi2-check abi2-rtl-policy abi2-rtl-compile abi2-rtl-unit abi2-rtl-full69 abi2-rtl-logits-fixture abi2-rtl-logits-100 abi2-all v1-profile-check v1-synth-check v1-fpga-synth-check v1-asic-synth-check v1-spad-synth-check clean

help:
	@$(PYTHON) -c "print('Single-Macro NPU targets:\n  structure  validate scaffold, filelist, timebase, and vector integrity\n  vectors    verify checked-in smoke vectors are reproducible\n  compare    compare the checked-in golden trace\n  lint       run structural and available external RTL lint\n  compile    compile and elaborate v0.1 RTL tests\n  unit       run v0.1 quantization and Macro DOT tests\n  smoke      run v0.1 descriptor-to-interrupt smoke tests\n  regress    run all available v0.1 checks\n  v1-image   regenerate the frozen Normal-block model image\n  v1-image-check verify the checked-in image byte-for-byte\n  v1-compile compile/elaborate the KWS-NPU ABI v1.2 RTL\n  v1-unit    run legacy-A24 trace checks and all ABI v1.2 RTL tests\n  abi2-check validate ABI2 schema, bundle/lowering/packer/compiler, and packed 69-op reference\n  abi2-rtl-policy enforce ASIC-safe source/filelist rules for the migration slice\n  abi2-rtl-compile compile/elaborate the isolated ABI2/A8 RTL migration slice\n  abi2-rtl-unit run all isolated ABI2/A8 RTL self-checking tests\n  abi2-rtl-full69 run the ABI2/A8 69-op RTL end-to-end test\n  abi2-rtl-logits-fixture export a compact real-speech multi-job logits fixture\n  abi2-rtl-logits-100 compile/elaborate once and run the compact fixture without inter-job reset\n  abi2-all   run ABI2 software contract and ABI2/A8 RTL tests\n  v1-profile-check verify FPGA/ASIC RTL profile policy\n  v1-synth-check synthesize v1.2 with V1_IMPL=fpga|asic\n  v1-fpga-synth-check synthesize the FPGA profile\n  v1-asic-synth-check synthesize the ASIC-safe profile\n  v1-spad-synth-check enforce the activation-SPAD BRAM mapping\n  check      alias for regress\n  clean      remove generated build output\n\nProfile selection: V1_IMPL=fpga|asic (default: fpga)\nOptional XSIM override: XSIM_BIN=<Vivado>/bin')"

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

v1-image:
	$(PYTHON) tools/gen_npu_image.py --spec model/v1/specs/normal_block_e2e.json --out model/v1/generated/normal_block_e2e

v1-image-check:
	$(PYTHON) tools/gen_npu_image.py --spec model/v1/specs/normal_block_e2e.json --out model/v1/generated/normal_block_e2e --check

v1-compile:
	$(PYTHON) scripts/run_v1_regression.py --compile-only $(XSIM_OPTION)

v1-unit:
	$(PYTHON) tools/test_gen_a24_descriptor_trace.py
	$(PYTHON) scripts/run_v1_regression.py $(XSIM_OPTION)

abi2-check:
	$(PYTHON) tools/abi2/gen_abi2.py --check
	$(PYTHON) tools/abi2/test_abi2.py
	$(PYTHON) -B -m unittest -v tools.test_w8a8_bundle_reader
	$(PYTHON) -B -m unittest -v tools.test_lower_kws_w8a8
	$(PYTHON) -B -m unittest -v tools.test_gen_npu_image_v2
	$(PYTHON) -B -m unittest -v tools.test_compile_kws_w8a8
	$(PYTHON) -B -m unittest -v tools.test_kws_abi2_reference
	$(PYTHON) -B -m unittest -v tools.test_verify_kws_w8a8_program
	$(PYTHON) -B -m unittest -v tools.test_export_kws_w8a8_rtl_fixture
	$(PYTHON) -B -m unittest -v tools.test_export_kws_w8a8_logits_fixture
	$(PYTHON) -B -m unittest -v tools.test_run_abi2_rtl_logits

abi2-rtl-policy:
	$(PYTHON) -B scripts/check_abi2_rtl_policy.py

abi2-rtl-compile: abi2-rtl-policy
	$(PYTHON) -B scripts/run_abi2_rtl_regression.py --compile-only $(XSIM_OPTION)

abi2-rtl-unit: abi2-rtl-policy
	$(PYTHON) -B scripts/run_abi2_rtl_regression.py $(XSIM_OPTION)

abi2-rtl-full69: abi2-rtl-policy
	$(PYTHON) -B scripts/run_abi2_rtl_regression.py --test abi2_kws_full69_e2e_tb $(XSIM_OPTION)

abi2-rtl-logits-fixture:
	$(if $(strip $(KWS_AUDIO_REFERENCE_ROOT)),,$(error KWS_AUDIO_REFERENCE_ROOT is required))
	$(if $(strip $(KWS_QAT_CHECKPOINT)),,$(error KWS_QAT_CHECKPOINT is required))
	$(if $(strip $(KWS_SOURCE_CHECKPOINT)),,$(error KWS_SOURCE_CHECKPOINT is required))
	$(if $(strip $(KWS_DATA_ROOT)),,$(error KWS_DATA_ROOT is required))
	$(PYTHON) -B tools/export_kws_w8a8_logits_fixture.py --image "$(ABI2_W8A8_IMAGE)" --manifest "$(ABI2_W8A8_MANIFEST)" --audio-reference-root "$(KWS_AUDIO_REFERENCE_ROOT)" --checkpoint "$(KWS_QAT_CHECKPOINT)" --source-checkpoint "$(KWS_SOURCE_CHECKPOINT)" --data-root "$(KWS_DATA_ROOT)" --dataset-version $(KWS_DATASET_VERSION) --dataset-seed $(KWS_DATASET_SEED) --sample-start $(ABI2_LOGITS_SAMPLE_START) --sample-count $(ABI2_LOGITS_SAMPLE_COUNT) --reference-batch-size $(ABI2_LOGITS_REFERENCE_BATCH_SIZE) --out-dir "$(ABI2_LOGITS_FIXTURE)" $(ABI2_LOGITS_FIXTURE_MODE)

abi2-rtl-logits-100: abi2-rtl-policy
	$(PYTHON) -B scripts/run_abi2_rtl_logits.py --fixture-dir "$(ABI2_LOGITS_FIXTURE)" --simulation-batch-size $(ABI2_LOGITS_SIMULATION_BATCH_SIZE) --report "$(ABI2_LOGITS_REPORT)" $(XSIM_OPTION)

abi2-all: abi2-check abi2-rtl-unit

v1-profile-check:
	$(PYTHON) scripts/check_v1_impl_profiles.py $(XSIM_OPTION)

v1-synth-check:
	vivado -mode batch -nolog -nojournal -notrace -source scripts/check_v1_synth.tcl -tclargs $(V1_IMPL)

v1-fpga-synth-check:
	$(MAKE) v1-synth-check V1_IMPL=fpga

v1-asic-synth-check:
	$(MAKE) v1-synth-check V1_IMPL=asic

v1-spad-synth-check:
	vivado -mode batch -nolog -nojournal -notrace -source scripts/check_v1_spad_synth.tcl

clean:
	$(PYTHON) -c "import shutil; shutil.rmtree('build', ignore_errors=True)"
