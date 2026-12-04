# Official Questa vcover structural exclusions for KWS V3 (VB31/VQ04, N32/M4, STR1-only)
# Strictly scoped to W-COV-01 & W-COV-02 documented in docs/verification/kws_v3_codecov_waivers_20261203.json.
# W-COV-03 (static schedule ROM functions) is already handled by pragma coverage off in kws_stream_profile.svh.

# W-COV-01: abi2_copy_engine is structurally unreachable in V3 (0 COPY descriptors in 69-op schedule).
coverage exclude -du work.abi2_copy_engine

# W-COV-02: Legacy finite-job descriptor staging, finite DMA, and finite START paths in abi2_kws_csr
# are permanently tied off to 0/SLVERR in V3 STR1-only top (verified via finite-aperture SLVERR tests
# and V2 UVM 129-bin closure).
coverage exclude -du work.abi2_kws_csr

# Note: W-COV-04 (abi2_cim_dense_engine::ST_EMIT_HI, unreachable under N32/M4 CIM_M==4)
# is formally tracked in docs/verification/kws_v3_codecov_waivers_20261204.json.
