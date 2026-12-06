# Official Questa vcover structural & architectural exclusions for KWS V3 RTL-Freeze (VQ04/PQ04, N32/M4, STR1 1.2)
# Verified zero-warning on QuestaSim-64 2021.4_2 (one -togglenode target per line, ascending [low:high] bit range).
# Every waiver below is formally documented in docs/verification/kws_v3_codecov_waivers_20261206.json.

# =============================================================================
# 1. Module-level unreachable legacy/unused engines (W-COV-01, W-COV-02)
# =============================================================================
coverage exclude -du work.abi2_copy_engine -comment "W-COV-01: 0 COPY ops in V3 69-op schedule"
coverage exclude -du work.abi2_kws_csr -comment "W-COV-02: finite-mode CSR tied off in STR1-only top"

# =============================================================================
# 2. Line/FSM-level unreachable paths (W-COV-04, W-COV-05)
# =============================================================================
coverage exclude -du work.abi2_cim_dense_engine -fstate state_q ST_EMIT_HI -comment "W-COV-04: CIM_M==4 N32/M4 single-packet emit"
coverage exclude -du work.abi2_cim_dense_engine -ftrans state_q ST_COMPUTE_RESULT->ST_EMIT_HI ST_EMIT_LO->ST_EMIT_HI ST_EMIT_HI->ST_IDLE ST_EMIT_HI->ST_NEXT_TILE ST_EMIT_HI->ST_EMIT_HI -comment "W-COV-04: transitions of unreachable ST_EMIT_HI"
coverage exclude -du work.abi2_execute_fabric -linerange 300-302 338 352-353 468-473 542-553 571-578 919-929 959-969 -code sbce -comment "W-COV-05: unreachable ROUTE_COPY and defensive FSM default trap in V3"

# =============================================================================
# 3. Signal/bit-level Toggle exclusions for architecturally constant/tied-off ports (W-COV-06 .. W-COV-09)
# =============================================================================
# W-COV-06: Tied-off finite-mode core/DMA/descriptor/CU ports in abi2_kws_axi_top (STR1-only).
foreach sig {
  atomic_start_ready
  core_busy
  core_completion_barriers[0:6]
  core_completion_cim[0:6]
  core_completion_error.descriptor_index[0:6]
  core_completion_error.detail[0:7]
  core_completion_final_role
  core_completion_job_id[0:15]
  core_completion_nfu[0:6]
  core_completion_ready
  core_completion_retired[0:6]
  core_completion_success
  core_completion_swaps[0:6]
  core_completion_valid
  core_input_ready
  core_irq
  core_output_data[0:63]
  core_output_last
  core_output_valid
  core_phase[0:3]
  core_start_valid
  core_weight_ready
  core_param_ready
  core_lut_ready
  dma_active
  dma_busy
  dma_done
  dma_error
  dma_input_data[0:63]
  dma_input_last
  dma_input_valid
  dma_output_ready
  dma_result_error_address[0:63]
  dma_start_valid
  csr_input_addr[0:63]
  csr_output_addr[0:63]
  task_input_q[0:63]
  task_output_q[0:63]
  cu_task_input_addr_i[0:63]
  cu_task_output_addr_i[0:63]
  cu_task_input_bytes_i[0:31]
  cu_task_output_capacity_i[0:31]
  cu_result_bytes_o[0:31]
  cu_result_fault_addr_o[0:63]
} {
  catch {coverage exclude -du work.abi2_kws_axi_top -togglenode $sig -comment "W-COV-06: tied-off finite port in STR1-only top"}
}

# W-COV-07: Constant AXI4/AXI-Lite protocol attributes & unused upper write-strobe lanes [32:127].
coverage exclude -du work.kws_stream_result_writer -togglenode {req_strb_o[32:127]} -comment "W-COV-07: STR1 max 32B burst"
coverage exclude -du work.kws_soc_stream_session   -togglenode {w_req_strb[32:127]} -comment "W-COV-07: STR1 max 32B burst"
coverage exclude -du work.kws_soc_stream_session   -togglenode {req_strb_o[32:127]} -comment "W-COV-07: STR1 max 32B burst"
coverage exclude -du work.kws_soc_axi_transfer     -togglenode {strb_q[32:127]}     -comment "W-COV-07: STR1 max 32B burst"
coverage exclude -du work.kws_soc_axi_transfer     -togglenode {req_strb_i[32:127]} -comment "W-COV-07: STR1 max 32B burst"
foreach sig {
  x_req_strb[32:127]
  m_axi_arlock
  m_axi_awlock
  m_axi_arcache[0:3]
  m_axi_awcache[0:3]
  m_axi_arprot[0:2]
  m_axi_awprot[0:2]
  m_axi_arqos[0:3]
  m_axi_awqos[0:3]
  m_axi_arsize[0:2]
  m_axi_awsize[0:2]
  m_axi_arburst[0:1]
  m_axi_awburst[0:1]
  m_axi_arid[0:0]
  m_axi_awid[0:0]
  s_axil_awprot[0:2]
  s_axil_arprot[0:2]
} {
  catch {coverage exclude -du work.abi2_kws_axi_top -togglenode $sig -comment "W-COV-07: AXI4/AXIL constant protocol attributes"}
}

# W-COV-08: 64-bit AXI/L2 upper address bits [29:63] (PULPissimo L2 is strictly [0x1c00_0000..0x1c09_0000])
# and upper 64-bit sample/slot counters [20:63].
foreach sig {ring_addr_i[29:63] control_addr_i[29:63] ring_q[29:63] control_q[29:63] req_addr_o[29:63]} {
  catch {coverage exclude -du work.kws_stream_result_writer -togglenode $sig -comment "W-COV-08: L2 upper address bits [29:63]"}
}
foreach sig {req_addr_i[29:63] awaddr_o[29:63] araddr_o[29:63] req_end[29:64]} {
  catch {coverage exclude -du work.kws_soc_axi_transfer -togglenode $sig -comment "W-COV-08: L2 upper address bits [29:63]"}
}
foreach sig {descriptor_addr_i[29:63] descriptor_end[29:64] control_end[29:64]} {
  catch {coverage exclude -du work.kws_soc_descriptor_decode -togglenode $sig -comment "W-COV-08: L2 upper address bits [29:63]"}
}
foreach sig {w_req_addr[29:63] req_addr_o[29:63] samples_q[20:63] fmt_samples[20:63] source_count[20:63] fmt_slots[20:63]} {
  catch {coverage exclude -du work.kws_soc_stream_session -togglenode $sig -comment "W-COV-08: L2 upper addr and 64b high counters"}
}
foreach sig {m_axi_awaddr[29:63] m_axi_araddr[29:63] cu_task_audio_desc_addr_i[29:63] backend_decisions_i[10:31] backend_frames_i[10:31] backend_input_frame_o[10:31] backend_max_cycles_i[16:31]} {
  catch {coverage exclude -du work.abi2_kws_axi_top -togglenode $sig -comment "W-COV-08: L2 upper addr and high telemetry counters"}
}

# W-COV-09: ABI2 128-bit parameter record reserved zero padding bits [69:123].
coverage exclude -du work.abi2_program_preflight -togglenode {param_rsp_record_i[69:123]} -comment "W-COV-09: ABI2 param reserved zero bits"
coverage exclude -du work.kws_npu_stream_top     -togglenode {m_pdata[69:123]}            -comment "W-COV-09: ABI2 param reserved zero bits"
coverage exclude -du work.abi2_kws_axi_top       -togglenode {parameter_load_data[69:123]} -comment "W-COV-09: ABI2 param reserved zero bits"
coverage exclude -du work.abi2_shared_postop     -togglenode {scale_record_q[0][69:123]}  -comment "W-COV-09: ABI2 param reserved zero bits"
coverage exclude -du work.abi2_shared_postop     -togglenode {scale_record_q[1][69:123]}  -comment "W-COV-09: ABI2 param reserved zero bits"
coverage exclude -du work.abi2_shared_postop     -togglenode {scale_record_q[2][69:123]}  -comment "W-COV-09: ABI2 param reserved zero bits"
