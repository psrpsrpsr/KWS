"""Fail-closed runner gates; no simulator or DUT stimulus is involved."""
import copy
import hashlib
import json
import re
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from run_kws_fe_regression import (CHECKPOINT, check_negative, check_positive, invocation_directory,
    planned_invocations, simulation_plusargs, workspace_abort_expectations, READ_POISON_MARKERS, SUITES, CAPABILITY_POLICY)
from run_kws_fe_regression import COMPILE_SOURCE_FORMAT, compile_response_text, parse_compile_response
from run_kws_fe_regression import check_stream_axi_negative, check_new_stream_negative
from audit_kws_fe_regression import NEGATIVES, audit, frozen_negative_cases, frozen_capability_policy
from audit_kws_fe_closure import merge_records, bind_closure_policy

# Explicit pre-CSR-oracle negative matrix for historical cohort assertions.
PRE_ABORT_NEGATIVES = {key: value for key, value in NEGATIVES.items() if key != ('csr', 'BAD_ABORT_ORACLE')}
PRE_ABORT_POLICY = {suite: [c for c in caps if c not in ('csr_abort_4state_v1', 'pm_index_cancel_v2')]
                    for suite, caps in CAPABILITY_POLICY.items()}
CSR_ABORT_PASS = 'FE_CSR_PASS checks=220 requests=144 boot=15 jobs=6 results=5 flush_cancel=1 pending=0'
CSR_ABORT_EQ = 'FE_CSR_ABORT_EQ states=3 vectors=2688 legacy_cmd=2688 abort_out=2688 clock_edges=0 requests_added=0 jobs_added=0 results_added=0 scope=combinational_4state_classes pending=0'
CSR_ABORT_DETAILS = [f'FE_CSR_ABORT_EQ_STATE state={state} vectors=896 legacy_cmd=896 abort_out=896 clock_edges=0 requests_added=0 jobs_added=0 results_added=0' for state in ('idle', 'active', 'canceled')]
CSR_ABORT_NEGATIVE = 'FE_CSR_ABORT_ORACLE_FAIL BAD_ABORT_ORACLE state=idle vector=0 target=abort_cmd'
CSR_ABORT_SOURCE_PROOF = ('clock_run=0', 'clock_run=1', 'if(clock_run) clk=~clk',
    'legacy_cmd=(qv&&qr)&&qw&&!dut.error_c&&(qa==12\'h904)&&(masked==32\'d2);',
    'dut.abort_cmd!==legacy_cmd||ab!==legacy_ab', 'abort_probe("idle",0,0)',
    'abort_probe("active",1,0)', 'abort_probe("canceled",1,1)', CSR_ABORT_NEGATIVE)
PM_INDEX_DETAILS = [
    'FE_PM_INDEX_CANCEL_CASE index=255 requests=512 responses=512 writes=256 aligned=1 status=1 recovery_requests=514 recovery_responses=514 recovery_writes=257 readbacks=257 pending=0',
    'FE_PM_INDEX_CANCEL_CASE index=256 requests=514 responses=514 writes=257 aligned=1 status=1 recovery_requests=514 recovery_responses=514 recovery_writes=257 readbacks=257 pending=0',
]
PM_INDEX_EQ = 'FE_PM_INDEX_CANCEL checks=2 recoveries=2 aligned=2 readbacks=514 new_requests=0 new_mac=0 pending=0'
PM_INDEX_PASS = 'FE_PM_PASS chain_frames=232 power_jobs=241 mel_jobs=261 abort=13 flush=11 reset=2 errors=12 readbacks=72377 stalls=1 pending=0'
PM_INDEX_OLD_PASS = 'FE_PM_PASS chain_frames=232 power_jobs=239 mel_jobs=261 abort=11 flush=11 reset=2 errors=12 readbacks=71863 stalls=1 pending=0'

FRAME_NEXT_DETAILS = '\n'.join([
    'FE_FRAME_NEXT_CANCEL_CASE index=479 reads=480 writes=480 acks=480 recovery_frame=0 recovery_reads=480 recovery_writes=512 recovery_acks=512',
    'FE_FRAME_NEXT_CANCEL_CASE index=480 reads=480 writes=481 acks=481 recovery_frame=0 recovery_reads=480 recovery_writes=512 recovery_acks=512',
    'FE_FRAME_NEXT_CANCEL_CASE index=510 reads=480 writes=511 acks=511 recovery_frame=0 recovery_reads=480 recovery_writes=512 recovery_acks=512',
    'FE_FRAME_NEXT_CANCEL_CASE index=511 reads=480 writes=512 acks=512 recovery_frame=0 recovery_reads=480 recovery_writes=512 recovery_acks=512',
])

# Independent expected scalars derived from the ring TB stimulus, not emitted
# by the parser under test or copied from a future simulation PASS.
PCM_RING_PASS = ('FE_PCM_RING_PASS profiles=2 begins=11 loads=35403 discard=14981 load_errors=5 '
                 'reads=96987 real=96977 dummy=3 read_errors=7 acks=96985 flush_drops=2 '
                 'releases=209 release_errors=9 release_ignored=4 full_stalls=3 future_waits=18 '
                 'arbitration=9 begin_blocks=9 close_checks=3 reuse=6 flush=1 reset=1 pending=0 cycles=700000')
PCM_RING_PROFILES = [
    'FE_PCM_RING_PROFILE generation=0 epoch=4567 loads=16000 frame_reads=48480 reuse_reads=1 releases=101',
    'FE_PCM_RING_PROFILE generation=1 epoch=4567 loads=16000 frame_reads=48480 reuse_reads=1 releases=101',
]
PCM_RING_NEGATIVES = {
    'BAD_EXPECT': 'FE_PCM_RING_CHECKER_FAIL BAD_EXPECT tag=45670000 pcm=f03c expected=f03d',
    'EARLY_OVERWRITE': 'FE_PCM_RING_CHECKER_FAIL EARLY_OVERWRITE tag=45670400 pcm=307c expected=4c7c',
}

# Independently derived STREAM_PCM acceptance scalars, not parser output.
LOCAL_STREAM_PASS = ('FE_LOCAL_STREAM_PASS jobs=4 frames=404 bytes=16160 begins=7 starts=8 abort=1 '
                     'bad_config=1 flush=1 reset=1 local=4385420 mul=4539344 samples=193920 pcm=64000 pending=0')
LOCAL_STREAM_TOTAL = ('FE_LOCAL_STREAM_TOTAL pcm=64771 local_req=4407837 local_rsp=4407836 reset_drops=1 '
                      'mul_req=4562523 mul_rsp=4562523 sample_req=195588 sample_rsp=195588 dummy=1 releases=406 pending=0')
LOCAL_STREAM_CANCEL = ('FE_LOCAL_STREAM_CANCEL local=11208 mul=11589 samples=834 dummy=1 retired=5 '
                       'released=1 same_epoch_rebegin=1 pending=0')
LOCAL_STREAM_JOBS = [
    f'FE_LOCAL_STREAM_JOB job={job} wave={wave} epoch=4567 frames=101 pcm=16000 samples=48480 local=1096355 mul=1134836 power=25957 mel=4040 features=4040 releases=101 pending=0'
    for job, wave in enumerate((8, 9, 8, 9), 1)
]
LOCAL_STREAM_NEGATIVE = 'FE_LOCAL_STREAM_CHECKER_FAIL BAD_EXPECT wave=8 frame=0 byte=0'

# Explicit historical cohorts: extending current policy must not silently
# enlarge the old 24/25/26-suite scope asserted by compatibility tests.
BASELINE_24 = frozenset(('workspace_inplace', 'workspace_abort', 'workspace_alias', 'agu', 'bank_route',
    'mel_ram', 'shared_mul', 'arithmetic', 'memory', 'frame', 'butterfly', 'fft', 'energy', 'power_mel',
    'log', 'pcm_int8', 'sequencer', 'job', 'axi_transport', 'axi_full', 'csr', 'transport', 'tail', 'chain'))
RING_25 = BASELINE_24 | {'pcm_ring'}
LOCAL_STREAM_26 = RING_25 | {'local_stream'}
STREAM_CONTROL_28 = LOCAL_STREAM_26 | {'local_stream_fault', 'stream_control'}
STREAM_AXI_30 = STREAM_CONTROL_28 | {'stream_axi', 'stream_axi_abort'}
STREAM_FAULT_PASS = ('FE_LOCAL_STREAM_FAULT_PASS cases=4 begins=4 starts=3 normal_loads=771 illegal_loads=3 '
    'local_req=22416 local_rsp=22416 mul_req=23178 mul_rsp=23178 sample_req=1669 sample_rsp=1669 dummy=2 releases=2 pending=0')
STREAM_FAULT_CASES = [
    'FE_LOCAL_STREAM_FAULT_CASE id=1 prestart=1 illegal_load=1 synthetic_done=0',
    'FE_LOCAL_STREAM_FAULT_CASE id=2 start_race=1 status=2 samples=1 dummy=0 local=0 mul=0 retired=0 pending=0',
    'FE_LOCAL_STREAM_FAULT_CASE id=3 future_fault=1 status=2 local=11208 mul=11589 samples=834 dummy=1 retired=5 releases=1 pending=0',
    'FE_LOCAL_STREAM_FAULT_CASE id=4 recovery=1 status=1 local=11208 mul=11589 samples=834 dummy=1 retired=5 releases=1 pending=0',
]
STREAM_CONTROL_PASS = ('FE_STREAM_CONTROL_PASS preflights=4 aborts=2 poison=1 flushes=2 AR=4 R=5 '
                       'results=7 begins=5 core=0 pcm=0 pending=0')
STREAM_EXTENSION_NEGATIVES = {
    'local_stream_fault': {
        'BAD_EXPECT': 'FE_LOCAL_STREAM_FAULT_CHECKER_FAIL BAD_EXPECT case=3 expected_status=1 actual_status=2',
        'BAD_DRAIN': 'FE_LOCAL_STREAM_FAULT_CHECKER_FAIL BAD_DRAIN case=3 frame=1 index=353 pcm=257',
    },
    'stream_control': {'BAD_EXPECT': 'FE_STREAM_CONTROL_CHECKER_FAIL BAD_EXPECT address=900'},
}

# Expected per-mode literals come from the TB driver geometry, independently
# of the runner's expectation generator. MODE1 prefix is 81 R, 260 PCM, and
# one canceled FRAME request beyond 836 resident sample responses.
AXI_STREAM_EXPECTED = {
    'stream_axi': [
        'FE_AXI_STREAM_SCOPE mode=0 initial_resets=1 starts=2 same_epoch=17767 waves=8,9 jobs_without_reset=2',
        'FE_AXI_STREAM_JOB mode=0 index=1 wave=8 kind=success AR=251 R=4000 PCM=16000 AW=33 W=505 B=33 bytes=4040 retired=505 releases=101 local=1096355 mul=1134836 sample_real=48480 sample_dummy=0',
        'FE_AXI_STREAM_JOB mode=0 index=2 wave=9 kind=success AR=250 R=4000 PCM=16000 AW=32 W=505 B=32 bytes=4040 retired=505 releases=101 local=1096355 mul=1134836 sample_real=48480 sample_dummy=0',
        'FE_AXI_STREAM_LIFETIME mode=0 jobs=2 successes=2 aborted=0 frames=202 fft_stages=1818 fft_pairs=465408 frame_writes=103424 fft_reads=930816 fft_writes=930816 power_reads=51914 power_writes=51914 mel_reads=99586 mel_writes=8080 log_reads=8080 feature_writes=8080 accepted=2192710 responses=2192710 pending=0',
        'FE_AXI_STREAM_FLOW mode=0 seed={seed} early_starts=2 primed_257=2 credit_checks=501 tail_reservations=501 credit_stalls=20 read_compute_overlap=10 local_read_overlap=30 final_b_events=2 final_b_holds=64 sample_real=96960 sample_dummy=0',
        'FE_AXI_STREAM_PASS mode=0 jobs=2 successes=2 aborts=0 bytes=8080 AR=501 R=8000 PCM=32000 AW=65 W=1010 B=65 retired=1010 releases=202 local_requests=2192710 local_responses=2192710 mul_requests=2269672 mul_responses=2269672 pending=0',
    ],
    'stream_axi_abort': [
        'FE_AXI_STREAM_SCOPE mode=1 initial_resets=1 starts=2 same_epoch=17767 waves=8,9 jobs_without_reset=2',
        'FE_AXI_STREAM_JOB mode=1 index=1 wave=8 kind=cancel AR=6 R=81 PCM=260 AW=0 W=0 B=0 bytes=0 retired=5 releases=1 local=11211 mul=11592 sample_real=836 sample_dummy=1',
        'FE_AXI_STREAM_JOB mode=1 index=2 wave=9 kind=success AR=250 R=4000 PCM=16000 AW=32 W=505 B=32 bytes=4040 retired=505 releases=101 local=1096355 mul=1134836 sample_real=48480 sample_dummy=0',
        'FE_AXI_STREAM_LIFETIME mode=1 jobs=2 successes=1 aborted=1 frames=101 fft_stages=909 fft_pairs=232704 frame_writes=51712 fft_reads=465408 fft_writes=465408 power_reads=25957 power_writes=25957 mel_reads=49793 mel_writes=4040 log_reads=4040 feature_writes=4040 accepted=1107566 responses=1107566 pending=0',
        'FE_AXI_STREAM_FLOW mode=1 seed={seed} early_starts=2 primed_257=2 credit_checks=256 tail_reservations=255 credit_stalls=20 read_compute_overlap=10 local_read_overlap=30 final_b_events=1 final_b_holds=32 sample_real=49316 sample_dummy=1',
        'FE_AXI_STREAM_PASS mode=1 jobs=2 successes=1 aborts=1 bytes=4040 AR=256 R=4081 PCM=16260 AW=32 W=505 B=32 retired=510 releases=102 local_requests=1107566 local_responses=1107566 mul_requests=1146428 mul_responses=1146428 pending=0',
    ],
}
AXI_STREAM_NEGATIVES = {
    'stream_axi': {'CORRUPT_FEATURE': 'FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE',
                   'BAD_LIFETIME': 'FE_INPLACE lifetime oracle mismatch'},
    'stream_axi_abort': {'CORRUPT_FEATURE': 'FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE'},
}

# Literal, independently derived transaction table. It deliberately does not
# call the runner's generator to create its own supposed oracle. Each row is:
# key status detail(hex) address(hex) begins starts terminals AR R PCM discard
# AW W B features bytes zeroW r_faults b_faults f_faults foreignR ownR foreignB ownB.
STREAM_TRANSPORT_TABLE = '''
1.0 0 00 0 1 1 1 250 4000 16000 0 32 505 32 4040 4040 0 0 0 0 0 0 0 0
2.0 0 00 0 1 1 1 251 4000 16000 0 33 505 33 4040 4040 0 0 0 0 0 0 0 0
3.0 0 00 0 1 1 1 251 4000 16000 0 33 505 33 4040 4040 0 0 0 0 0 0 0 0
4.0 1 00 0 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
5.0 1 00 0 1 1 1 16 256 1024 0 0 0 0 0 0 0 0 0 0 0 0 0 0
6.0 1 00 0 1 0 0 1 16 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
7.0 1 00 0 1 0 0 1 16 1 1 0 0 0 0 0 0 0 0 0 0 0 0 0
8.0 1 00 0 1 1 1 250 4000 16000 0 0 0 0 1 0 0 0 0 0 0 0 0 0
9.0 2 30 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
10.0 2 30 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
11.0 2 30 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
12.0 2 30 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
13.0 2 30 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
14.0 2 30 0 1 0 0 250 4000 16000 16000 0 0 0 0 0 0 0 0 0 0 0 0 0
15.0 2 30 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
16.0 0 00 0 1 1 1 250 4000 16000 0 32 505 32 4040 4040 0 0 0 0 0 0 0 0
17.0 2 30 0 1 0 0 250 4000 16000 16000 0 0 0 0 0 0 0 0 0 0 0 0 0
17.1 0 00 0 1 1 1 250 4000 16000 0 32 505 32 4040 4040 0 0 0 0 0 0 0 0
18.0 2 13 2878 1 1 1 17 272 1084 60 0 0 0 0 0 0 1 0 0 0 0 0 0
19.0 2 11 2800 1 1 1 17 257 1024 0 0 0 0 0 0 0 1 0 0 1 1 0 0
20.0 2 12 2878 1 1 1 17 272 1084 60 0 0 0 0 0 0 1 0 0 1 1 0 0
21.0 1 00 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
21.1 1 00 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
22.0 2 30 0 1 1 1 250 4000 16000 0 0 0 0 0 0 0 0 0 0 0 0 0 0
22.1 2 30 0 1 1 1 250 4000 16000 0 0 0 0 0 0 0 0 0 0 0 0 0 0
23.0 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 2 1 0 0
23.1 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 1 1 0 0
23.2 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 1 1 0 0
24.0 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 3 1 0 0
25.0 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 1 1 0 0
26.0 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 1 1 0 0
27.0 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 3 1 0 0
28.0 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 2 1 0 0
29.0 2 12 2278 1 1 1 5 80 316 0 0 0 0 0 0 0 1 0 0 1 0 0 0
29.1 0 00 0 1 1 1 250 4000 16000 0 32 505 32 4040 4040 0 0 0 0 0 0 0 0
30.0 4 00 0 1 1 0 17 256 1024 0 0 0 0 0 0 0 0 0 0 0 0 0 0
30.1 0 00 0 1 1 1 250 4000 16000 0 32 505 32 4040 4040 0 0 0 0 0 0 0 0
31.0 1 00 0 1 1 1 250 4000 16000 0 32 505 32 4040 4040 0 0 0 0 0 0 0 0
31.1 2 30 0 1 1 1 250 4000 16000 0 32 505 32 4040 4040 0 0 0 0 0 0 0 0
32.0 2 25 12000 1 1 1 250 4000 16000 0 1 16 1 128 128 0 0 1 0 0 0 0 0
33.0 2 24 12000 1 1 1 250 4000 16000 0 1 16 1 128 128 0 0 1 0 0 0 1 1
34.0 2 30 0 1 1 1 250 4000 16000 0 1 16 1 128 128 0 0 1 0 0 0 1 1
35.0 2 31 0 1 1 1 250 4000 16000 0 0 0 0 1 0 0 0 0 1 0 0 0 0
35.1 2 31 0 1 1 1 250 4000 16000 0 0 0 0 1 0 0 0 0 1 0 0 0 0
36.0 2 25 12000 1 1 1 250 4000 16000 0 1 16 1 128 128 0 0 1 0 0 0 0 0
37.0 2 24 12000 1 1 1 250 4000 16000 0 1 16 1 128 128 0 0 1 0 0 0 0 1
38.0 2 31 8 1 1 1 250 4000 16000 0 1 16 1 9 8 15 0 0 1 0 0 0 0
38.1 2 31 f 1 1 1 250 4000 16000 0 1 16 1 16 8 15 0 0 1 0 0 0 0
39.0 1 00 0 1 1 1 250 4000 16000 0 1 16 1 8 8 15 0 0 0 0 0 0 0
40.0 1 00 0 1 1 1 250 4000 16000 0 1 16 1 8 0 16 0 0 0 0 0 0 0
41.0 3 01 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
41.1 3 01 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
41.2 3 01 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
41.3 3 01 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
41.4 3 01 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
41.5 3 01 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
41.6 3 01 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
41.7 3 01 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
42.0 1 00 0 1 1 1 250 4000 16000 14976 0 0 0 0 0 0 0 0 0 0 0 0 0
42.1 2 13 2878 1 1 1 17 272 1084 60 0 0 0 0 0 0 1 0 0 0 0 0 0
'''
STREAM_TRANSPORT_PASS = 'FE_AXI_STREAM_PASS selected=0 cases=42 checks=60 successes=7 cancels=11 errors=33 bad_configs=8 flushes=2 resets=1 permutations=6 aligned_drains=2 pending=0'
STREAM_TRANSPORT_V1_PASS = 'FE_AXI_STREAM_PASS selected=0 cases=42 checks=59 successes=7 cancels=11 errors=32 bad_configs=8 flushes=2 resets=1 permutations=6 aligned_drains=2 pending=0'
STREAM_BOUNDARY = 'FE_AXI_STREAM_BOUNDARY pre_cancel_service=1 final_b_service=1 ack_tail=1 ack_tail_terminal=1'
STREAM_TAIL_PASS = 'FE_STREAM_CONTROL_TAIL_PASS jobs=3 results=3 aborts=1 faults=1 successes=1 aligned=2 feature_bytes=12120 pending=0'
STREAM_NEW_NEGATIVES = {
    'stream_transport': 'FE_AXI_STREAM_CHECKER_FAIL BAD_EXPECT case=1 sub=0 wave=8 byte=0',
    'stream_tail': 'FE_STREAM_TAIL_CHECKER_FAIL BAD_EXPECT',
}


def independent_stream_log(suite, seed=1, include_pack_x=True):
    if suite == 'stream_tail':
        return '\n'.join([
            f'FE_STREAM_TAIL_SCOPE seed={seed} test_case=-1 initial_resets=1 jobs_without_reset=3',
            *[f'FE_STREAM_TAIL_JOB case={c} sample={c%2} epoch={100+c} result={result} features=4040 frames=101 retired=505 AR=251 R=4000 AW=33 W=505 B=33 cycles=4000000 pending=0'
              for c, result in enumerate(('00000001', '00002502', '00000000'))],
            'FE_STREAM_TAIL_TRAFFIC reads=38 writes=44 R=38 B=44 AR=38 AW=44 W=44 pending=0',
            'FE_STREAM_TAIL_STALL AR=10 AW=11 W=12 R=13 tail_holds=96',
            f'FE_STREAM_TAIL_FLOW seed={seed} test_case=-1 begins=3 early_starts=3 primed_257=3 releases=303 credit_checks=753 tail_reservations=753 local_requests=3289065 local_responses=3289065 mul_requests=3404508 mul_responses=3404508 feature_requests=12120 credit_stalls=15 read_compute_overlap=16 local_read_overlap=17 pending=0', STREAM_TAIL_PASS])
    lines = []
    rows = STREAM_TRANSPORT_TABLE.strip().splitlines()
    assert len(rows) == 60
    if not include_pack_x:rows = [row for row in rows if not row.startswith('38.1 ')]
    for index, row in enumerate(rows):
        values = row.split();assert len(values) == 24, row
        c, sub = map(int, values[0].split('.'));code = int(values[1]);report = int(code != 4)
        starts, terminals = int(values[5]), int(values[6])
        names = ('AR', 'R', 'PCM', 'discard', 'AW', 'W', 'B', 'features', 'bytes', 'zeroW',
                 'r_faults', 'b_faults', 'f_faults', 'foreignR', 'ownR', 'foreignB', 'ownB')
        fields = dict(zip(names, map(int, values[7:])))
        record = dict(case=c, sub=sub, status=code, detail=f'{int(values[2], 16):02x}', address=f'{int(values[3], 16):016x}',
            wave=9 if (c, sub) in ((2, 0), (30, 1)) else 8, begins=int(values[4]), starts=starts,
            terminals=terminals, certificates=terminals)
        for name in names[:10]:record[name] = fields[name]
        record.update(reports=report, acks=report)
        for name in names[10:]:record[name] = fields[name]
        record['pending'] = 0
        lines.append('FE_AXI_STREAM_CASE ' + ' '.join(f'{k}={v}' for k, v in record.items()))
        if index == len(rows)-1 or int(rows[index+1].split('.')[0]) != c:
            lines.append(f'FE_AXI_STREAM_GROUP case={c} completed=1')
    lines += [STREAM_BOUNDARY,
        f'FE_AXI_STREAM_COVER seed={seed} begin_stalls=1 core_stalls=2 ar_stalls=3 pcm_stalls=4 aw_stalls=5 w_stalls=6 full_blocks=7 early_starts=8 discard_no_credit=9 final_b_holds=10 permutations=6 aligned_drains=2',
        STREAM_TRANSPORT_PASS if include_pack_x else STREAM_TRANSPORT_V1_PASS]
    return '\n'.join(lines)


class GateTests(unittest.TestCase):
    @staticmethod
    def probe_log(suite, current=True):
        if suite == 'csr':
            return '\n'.join([*CSR_ABORT_DETAILS, CSR_ABORT_EQ, CSR_ABORT_PASS] if current else [CSR_ABORT_PASS])
        return '\n'.join([READ_POISON_MARKERS['power_mel'], *PM_INDEX_DETAILS, PM_INDEX_EQ, PM_INDEX_PASS]
                         if current else [READ_POISON_MARKERS['power_mel'], PM_INDEX_OLD_PASS])

    @classmethod
    def probe_fixture(cls, suite, current=True):
        path, report, files = cls.audit_fixture()
        root, snapshot = path.parent, Path(report['snapshot']);top, profile = SUITES[suite]
        def put(p, text):files[p] = text.encode();return hashlib.sha256(files[p]).hexdigest()
        sources = report['source_sha256'];sources.pop('tb/v1/frontend/kws_fe_csr_tb.sv')
        sources.pop('tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh')
        text = f'module {top}; ' + ('kws_fe_csr dut();' if suite == 'csr' else '') + ' endmodule\n// ' + cls.probe_log(suite, current)
        if suite == 'csr' and current:text += '\n// ' + '\n// '.join(CSR_ABORT_SOURCE_PROOF)
        sources['tb/v1/frontend/' + top + '.sv'] = put(snapshot / 'tb/v1/frontend' / (top + '.sv'), text)
        rtl = 'rtl/v1/frontend/kws_fe_' + ('csr' if suite == 'csr' else 'power_mel') + '.sv'
        sources[rtl] = put(snapshot / rtl, 'module kws_fe_' + suite + '; endmodule')
        policy = copy.deepcopy(CAPABILITY_POLICY if current else PRE_ABORT_POLICY)
        targets = {'BAD_EXPECT': 'CSR read mismatch'} if suite == 'csr' else {}
        if suite == 'csr' and current:targets['BAD_ABORT_ORACLE'] = CSR_ABORT_NEGATIVE
        sources['scripts/run_kws_fe_regression.py'] = put(snapshot / 'scripts/run_kws_fe_regression.py',
            'CAPABILITY_POLICY = ' + repr(policy) + '\ncases = '
            + repr([(suite, injection, target) for injection, target in targets.items()]) + '\n')
        fr = dict(passed=True, checkpoint_sha256=CHECKPOINT, sources={}, frames=232)
        fr['assets' if profile == 'control' else 'files'] = {}
        fh = put(root / 'fixtures' / profile / 'report.json', json.dumps(fr))
        report.update(suites=[suite], fixtures={profile: dict(report_sha256=fh, assets={})},
                      stages=report['stages'][:3], runs=[], negatives=[])
        def stage(name, command, log, directory=root):
            p = directory / (name + '.log')
            report['stages'].append(dict(stage=name, command=command, cwd=str(directory), log=str(p),
                sha256=put(p, log), exit_code=0, timeout=False))
        hdl = [str(snapshot / name) for name in sources if name.endswith('.sv')]
        stage('compile', ['xvlog.bat', '--sv', '--include', str(snapshot), *hdl],
              '\n'.join(f'Analyzing SystemVerilog file "{p}"' for p in hdl))
        elab = [top, '--snapshot', suite, '--timescale', '1ns/1ps', '--mt', 'off']
        stage('elab_' + suite, ['xelab.bat', *elab], 'Running: /tools/xelab.exe ' + ' '.join(elab) + '\nBuilt simulation snapshot ' + suite + '\n')
        for seed, injection in [(1, None), (7, None), *[(1, k) for k in targets]]:
            plusargs = simulation_plusargs(suite, seed, injection=injection)
            command = ['xsim.bat', suite, '--R', '--onerror', 'quit', '--onfinish', 'quit', '--nosignalhandlers', '--sv_seed', str(seed)]
            for value in plusargs:command += ['--testplusarg', f'"{value}"']
            startup = '# xsim {' + suite + '}' + ''.join(f' -testplusarg "{value}"' for value in plusargs)
            startup += f' -autoloadwcfg -runall -onfinish quit -onerror quit -nosignalhandlers -sv_seed {seed}\n'
            if injection:
                directory = root / ('negative_' + suite + '_' + injection.lower())
                stage('negative', command, startup + 'Fatal: ' + targets[injection] + '\n', directory)
                report['negatives'].append(dict(suite=suite, injection=injection, expected=targets[injection], passed=True, directory=str(directory)))
            else:
                directory = root / f'{suite}_{seed}';marker = CSR_ABORT_PASS if suite == 'csr' else PM_INDEX_PASS if current else PM_INDEX_OLD_PASS
                stage('run', command, startup + cls.probe_log(suite, current) + '\n', directory)
                report['runs'].append(dict(suite=suite, seed=seed, passed=True, marker=marker, log=str(directory / 'run.log')))
        return path, report, files

    def test_csr_pm_probes_precise_markers_scope_counts_and_negatives(self):
        for suite in ('csr', 'power_mel'):
            flags = dict(require_csr_abort=suite == 'csr', require_pm_index=suite == 'power_mel', require_read_poison=suite == 'power_mel')
            valid = self.probe_log(suite)
            check_positive(suite, valid, {'frames': 232}, **flags)
            for line in valid.splitlines():
                for bad in (valid.replace(line, '', 1), valid + '\n' + line, valid + '\nFE_UNEXPECTED field=1'):
                    with self.subTest(suite=suite, line=line), self.assertRaises(ValueError):check_positive(suite, bad, {'frames': 232}, **flags)
                for match in re.finditer(r'\b(\w+)=([0-9]+)(?= |$)', line):
                    changed = line[:match.start(2)] + ('0' if match[1] == 'stalls' else str(int(match[2])+1)) + line[match.end(2):]
                    with self.subTest(suite=suite, field=match[1]), self.assertRaises(ValueError):
                        check_positive(suite, valid.replace(line, changed, 1), {'frames': 232}, **flags)
            details = CSR_ABORT_DETAILS if suite == 'csr' else PM_INDEX_DETAILS
            with self.assertRaises(ValueError):check_positive(suite, valid.replace(details[0] + '\n' + details[1], details[1] + '\n' + details[0]), {'frames': 232}, **flags)
            with self.assertRaises(ValueError):check_positive(suite, self.probe_log(suite, False), {'frames': 232}, **flags)
        log = 'Fatal: ' + CSR_ABORT_NEGATIVE + '\n';check_negative(log, CSR_ABORT_NEGATIVE)
        for bad in (log.replace('idle', 'active'), log.replace('vector=0', 'vector=1'), log.replace('abort_cmd', 'abort_o'),
                    log + 'Fatal: unrelated\n', log + 'FE_CSR_ABORT_EQ_STATE state=idle\n', log + CSR_ABORT_PASS,
                    log + 'WARNING: extra\n'):
            with self.assertRaises(ValueError):check_negative(bad, CSR_ABORT_NEGATIVE)
        with self.assertRaises(ValueError):check_positive('csr', self.probe_log('csr').replace('combinational_4state_classes', 'axi_unknown_tolerant'), {}, require_csr_abort=True)

    def test_csr_pm_probe_audit_capabilities_source_and_history(self):
        for suite, capability in (('csr', 'csr_abort_4state_v1'), ('power_mel', 'pm_index_cancel_v2')):
            path, baseline, files = self.probe_fixture(suite)
            record = self.audit_memory(path, baseline, files)
            self.assertTrue(all(capability in item['capabilities'] for item in record['verified_capabilities']))
            snapshot = Path(baseline['snapshot']);tb = 'tb/v1/frontend/' + SUITES[suite][0] + '.sv'
            proofs = (*CSR_ABORT_SOURCE_PROOF, 'FE_CSR_ABORT_EQ ', 'FE_CSR_ABORT_EQ_STATE ') if suite == 'csr' else ('FE_PM_INDEX_CANCEL ', 'FE_PM_INDEX_CANCEL_CASE ')
            for proof in proofs:
                report, contents = copy.deepcopy(baseline), dict(files);p = snapshot / tb
                contents[p] = contents[p].replace(proof.encode(), b'REMOVED');report['source_sha256'][tb] = hashlib.sha256(contents[p]).hexdigest()
                with self.subTest(suite=suite, proof=proof), self.assertRaises(ValueError):self.audit_memory(path, report, contents)
            for idx in (5, 6):
                report, contents = copy.deepcopy(baseline), dict(files);stage = report['stages'][idx];p = Path(stage['log'])
                body = self.probe_log(suite, False);startup = contents[p].decode().split('\n')[0]
                contents[p] = (startup + '\n' + body + '\n').encode();stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
                with self.assertRaises(ValueError):self.audit_memory(path, report, contents)
            if suite == 'csr':
                report = copy.deepcopy(baseline);report['stages'].pop();report['negatives'].pop()
                with self.assertRaises(ValueError):self.audit_memory(path, report, files)
            path, old, contents = self.probe_fixture(suite, False);historical = self.audit_memory(path, old, contents)
            self.assertTrue(all(capability not in item['capabilities'] for item in historical['verified_capabilities']))
            source = contents[Path(old['snapshot']) / 'scripts/run_kws_fe_regression.py']
            with self.assertRaisesRegex(ValueError, 'current capability policy'):bind_closure_policy([historical], source)
            negatives, policy, _ = bind_closure_policy([historical], source, historical=True)
            result = merge_records([historical], [suite], [1, 7], negatives, policy, historical=True)
            self.assertEqual(result['closure_scope'], 'historical');self.assertFalse(result['full_current_validation_matrix'])
            with self.assertRaisesRegex(ValueError, 'missing verified capabilities'):
                merge_records([historical], [suite], [1, 7], negatives, CAPABILITY_POLICY)

    def test_csr_pm_native_windows_manifest_role_identity(self):
        # The real Windows runner records relative_path via str(Path), not
        # as_posix(). Preserve the files/hashes; only manifest separator style
        # changes, exactly as observed in the 164838-208964 immutable report.
        for suite in ('csr', 'power_mel'):
            path, baseline, files = self.probe_fixture(suite)
            expected = self.audit_memory(path, baseline, files)['verified_capabilities']
            for mixed in (False, True):
                report = copy.deepcopy(baseline)
                report['source_sha256'] = {(name.replace('/', '\\') if not mixed or index % 2 else name): digest
                    for index, (name, digest) in enumerate(baseline['source_sha256'].items())}
                self.assertTrue(any('\\' in name for name in report['source_sha256']))
                self.assertEqual(self.audit_memory(path, report, files)['verified_capabilities'], expected)
                missing = 'rtl/v1/frontend/kws_fe_' + suite + '.sv'
                report['source_sha256'] = {name: digest for name, digest in report['source_sha256'].items()
                    if name.replace('\\', '/') != missing}
                with self.assertRaises(ValueError):self.audit_memory(path, report, files)

    @staticmethod
    def new_stream_negative_log(suite, seed=1):
        prefix = (f'FE_STREAM_TAIL_SCOPE seed={seed} test_case=-1 initial_resets=1 jobs_without_reset=3\n'
                  if suite == 'stream_tail' else '')
        return prefix + 'Fatal: ' + STREAM_NEW_NEGATIVES[suite] + '\n'

    @classmethod
    def new_stream_fixture(cls, suite, include_pack_x=True):
        path, report, files = cls.stream_axi_fixture('stream_axi')
        root, snapshot = path.parent, Path(report['snapshot'])
        def put(p, text):
            files[p] = text.encode();return hashlib.sha256(files[p]).hexdigest()
        top, profile = SUITES[suite]
        sources = report['source_sha256']
        sources.pop('tb/v1/frontend/kws_fe_axi_stream_tb.sv')
        sources.pop('tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh')
        instance, selector = ('kws_fe_axi_stream_job', 'CASE_ID') if suite == 'stream_transport' else ('kws_fe_axil_stream_top', 'TEST_CASE')
        additions = {'tb/v1/frontend/' + top + '.sv': 'module ' + top + '; ' + instance + ' dut(); endmodule\n'
            + '// $value$plusargs("' + selector + '=%d", selected)\n// ' + independent_stream_log(suite, include_pack_x=include_pack_x)
            + '\n// ' + STREAM_NEW_NEGATIVES[suite]}
        if suite == 'stream_transport' and include_pack_x:
            additions['tb/v1/frontend/' + top + '.sv'] += "\n// fd<=(f_mode!=0&&feature_saved==f_fault_byte)?8'hxx:fixture;\n// if(fd!==8'hxx) fail();\n// if(m_axi_wvalid&&(m_axi_wstrb===8'h00)&&(m_axi_wdata!==64'd0)) fail();\n// f_fault_byte=mode==0?8:15;"
        if suite == 'stream_tail':
            additions.update({
                'rtl/v1/frontend/kws_fe_axil_stream_top.sv': 'module kws_fe_axil_stream_top; abi2_axil_adapter adapter(); kws_fe_csr csr(); kws_fe_axi_stream_top core(); endmodule',
                'rtl/v1/frontend/kws_fe_csr.sv': 'module kws_fe_csr; endmodule',
                'rtl/kws/control/abi2_axil_adapter.sv': 'module abi2_axil_adapter; endmodule',
            })
        for name, content in additions.items():sources[name] = put(snapshot / name, content)
        runner = 'scripts/run_kws_fe_regression.py'
        fixture_policy = copy.deepcopy(CAPABILITY_POLICY)
        if not include_pack_x:fixture_policy['stream_transport'] = ['stream_transport_matrix_v1']
        sources[runner] = put(snapshot / runner, 'COMPILE_SOURCE_FORMAT = ' + repr(COMPILE_SOURCE_FORMAT)
            + '\n# --workspace-abort-mode\nCAPABILITY_POLICY = ' + repr(fixture_policy)
            + '\ncases = ' + repr([(suite, 'BAD_EXPECT', STREAM_NEW_NEGATIVES[suite])]) + '\n')
        if profile == 'job':
            assets = {name: '0000\n' for name in ('program.mem', 'pcm.mem', 'job_counts.mem', 'job_features.mem')}
            metadata = dict(waves=12, frames_per_job=101, feature_bytes_per_job=4040)
        else:
            assets = {name: '00\n' for name in ('pcm_0.mem', 'pcm_1.mem', 'features_0.mem', 'features_1.mem')}
            metadata = dict(packed_checks=648)
        hashes = {name: put(root / 'fixtures' / profile / name, text) for name, text in assets.items()}
        fr = dict(passed=True, checkpoint_sha256=CHECKPOINT, sources={}, **metadata)
        fr['assets' if profile == 'control' else 'files'] = hashes
        fixture_hash = put(root / 'fixtures' / profile / 'report.json', json.dumps(fr))
        report.update(fixtures={profile: dict(report_sha256=fixture_hash, assets=hashes)}, suites=[suite],
            stages=report['stages'][:3], runs=[], negatives=[], negative_invocations=1)
        def stage(name, command, log, directory=root):
            logfile = directory / (name + '.log')
            report['stages'].append(dict(stage=name, command=command, cwd=str(directory), log=str(logfile),
                sha256=put(logfile, log), timeout=False, exit_code=0))
        hdl = [snapshot / name for name in sources if name.endswith('.sv')]
        response = root / 'compile_sources.f'
        report['compile_response'] = dict(format=COMPILE_SOURCE_FORMAT, path=str(response),
            sha256=put(response, compile_response_text(hdl, snapshot)), sources=[p.as_posix() for p in hdl])
        stage('compile', ['xvlog.bat', '--sv', '--include', str(snapshot), '--file', str(response)],
              '\n'.join(f'Analyzing SystemVerilog file "{p}"' for p in hdl))
        elab = [top, '--snapshot', suite, '--timescale', '1ns/1ps', '--mt', 'off']
        stage('elab_' + suite, ['xelab.bat', *elab], 'Running: /tools/xelab.exe ' + ' '.join(elab)
              + '\nBuilt simulation snapshot ' + suite + '\n')
        for seed, injection in ((1, None), (7, None), (1, 'BAD_EXPECT')):
            values = simulation_plusargs(suite, seed, injection=injection)
            command = ['xsim.bat', suite, '--R', '--onerror', 'quit', '--onfinish', 'quit',
                       '--nosignalhandlers', '--sv_seed', str(seed)]
            for value in values:command += ['--testplusarg', f'"{value}"']
            startup = '# xsim {' + suite + '}' + ''.join(f' -testplusarg "{value}"' for value in values)
            startup += f' -autoloadwcfg -runall -onfinish quit -onerror quit -nosignalhandlers -sv_seed {seed}\n'
            if injection:
                directory = root / ('negative_' + suite + '_bad_expect')
                stage('negative', command, startup + cls.new_stream_negative_log(suite), directory)
                report['negatives'].append(dict(suite=suite, injection=injection, expected=STREAM_NEW_NEGATIVES[suite],
                    case_id=None, bridge=False, passed=True, directory=str(directory)))
            else:
                directory = root / f'{suite}_{seed}'
                stage('run', command, startup + independent_stream_log(suite, seed, include_pack_x) + '\n', directory)
                report['runs'].append(dict(suite=suite, seed=seed, case_id=None, bridge=False, passed=True,
                    marker=(STREAM_TRANSPORT_PASS if include_pack_x else STREAM_TRANSPORT_V1_PASS) if suite == 'stream_transport' else STREAM_TAIL_PASS,
                    log=str(directory / 'run.log')))
            for name, text in assets.items():put(directory / name, text)
        return path, report, files

    def test_new_stream_exact_markers_all_fields_order_and_seed(self):
        flexible = {'cycles', 'begin_stalls', 'core_stalls', 'ar_stalls', 'pcm_stalls', 'aw_stalls',
            'w_stalls', 'full_blocks', 'discard_no_credit', 'final_b_holds', 'credit_stalls',
            'read_compute_overlap', 'local_read_overlap'}
        for suite in STREAM_NEW_NEGATIVES:
            valid = independent_stream_log(suite)
            self.assertEqual(check_positive(suite, valid, {}, expected_seed=1),
                STREAM_TRANSPORT_PASS if suite == 'stream_transport' else STREAM_TAIL_PASS)
            check_positive(suite, independent_stream_log(suite, 7), {}, expected_seed=7)
            for line in valid.splitlines():
                for broken in (valid.replace(line, '', 1), valid + '\n' + line, valid + '\n' + line.split()[0] + ' '):
                    with self.subTest(suite=suite, line=line), self.assertRaises(ValueError):
                        check_positive(suite, broken, {}, expected_seed=1)
                for match in re.finditer(r'\b(\w+)=(-?[0-9a-f]+)(?= |$)', line):
                    field = match[1]
                    dynamic = field in flexible or (field == 'early_starts' and 'COVER ' in line)
                    dynamic |= 'TAIL_STALL ' in line and field in ('AR', 'AW', 'W', 'R', 'tail_holds')
                    replacement = '0' if dynamic else str(int(match[2], 16 if field in ('detail', 'address', 'result') else 10) + 1)
                    changed = line[:match.start(2)] + replacement + line[match.end(2):]
                    with self.subTest(suite=suite, field=field, line=line), self.assertRaises(ValueError):
                        check_positive(suite, valid.replace(line, changed, 1), {}, expected_seed=1)
            lines = valid.splitlines()
            for prefix in (('FE_AXI_STREAM_CASE ', 'FE_AXI_STREAM_GROUP ') if suite == 'stream_transport' else ('FE_STREAM_TAIL_JOB ',)):
                indices = [i for i, line in enumerate(lines) if line.startswith(prefix)]
                shuffled = lines.copy();a, b = indices[:2];shuffled[a], shuffled[b] = shuffled[b], shuffled[a]
                with self.assertRaises(ValueError):check_positive(suite, '\n'.join(shuffled), {}, expected_seed=1)
            for seed in (None, True, 0, 7):
                with self.assertRaises(ValueError):check_positive(suite, valid, {}, expected_seed=seed)
            for case_id, bridge in ((1, False), (None, True)):
                with self.assertRaises(ValueError):check_positive(suite, valid, {}, expected_seed=1, workspace_case=case_id, workspace_bridge=bridge)
            for suffix in ('\nFE_UNRELATED_PASS ok=1', '\nFatal: another checker', '\nWARNING: simulation warning'):
                with self.assertRaises(ValueError):check_positive(suite, valid + suffix, {}, expected_seed=1)

    def test_new_stream_precise_negatives_and_boundary(self):
        for suite, target in STREAM_NEW_NEGATIVES.items():
            self.assertEqual(NEGATIVES[suite, 'BAD_EXPECT'], target)
            valid = self.new_stream_negative_log(suite)
            check_negative(valid, target);check_new_stream_negative(suite, valid)
            for broken in (valid.replace(target, target + ' wrong-target'), valid.replace(target, 'unrelated failure'),
                           valid + 'Fatal: ' + target + '\n', valid + 'FE_UNRELATED_PASS ok=1\n', valid + 'WARNING: extra diagnostic\n'):
                with self.assertRaises(ValueError):check_negative(broken, target)
            if suite == 'stream_transport':
                for old, new in (('case=1', 'case=2'), ('sub=0', 'sub=1'), ('wave=8', 'wave=9'), ('byte=0', 'byte=1')):
                    with self.assertRaises(ValueError):check_negative(valid.replace(old, new), target)
                for marker in ('FE_AXI_STREAM_CASE ', 'FE_AXI_STREAM_GROUP ', 'FE_AXI_STREAM_BOUNDARY ', 'FE_AXI_STREAM_COVER '):
                    with self.assertRaises(ValueError):check_new_stream_negative(suite, valid + marker + 'bad=1')
            else:
                scope = valid.splitlines()[0]
                for broken in (valid.replace(scope, ''), valid + scope, valid.replace('seed=1', 'seed=7'),
                               valid.replace('test_case=-1', 'test_case=0'), valid.replace('initial_resets=1', 'initial_resets=2'),
                               valid.replace('jobs_without_reset=3', 'jobs_without_reset=1')):
                    with self.assertRaises(ValueError):check_new_stream_negative(suite, broken)
                for marker in ('JOB', 'TRAFFIC', 'STALL', 'FLOW'):
                    with self.assertRaises(ValueError):check_new_stream_negative(suite, valid + 'FE_STREAM_TAIL_' + marker + ' bad=1')

    def test_stream_transport_rejects_undeclared_fe_markers(self):
        valid = independent_stream_log('stream_transport')
        for marker in ('FE_AXI_STREAM_UNEXPECTED count=1', 'FE_OTHER status=0',
                       ' FE_AXI_STREAM_CASE case=1', 'FE_AXI_STREAM_CASE_SUFFIX case=1'):
            with self.subTest(marker=marker), self.assertRaises(ValueError):
                check_positive('stream_transport', valid + '\n' + marker, {}, expected_seed=1)

    def test_stream_tail_rejects_undeclared_fe_markers(self):
        valid = independent_stream_log('stream_tail')
        for marker in ('FE_STREAM_TAIL_UNEXPECTED count=1', 'FE_OTHER status=0',
                       '\tFE_STREAM_TAIL_SCOPE seed=1', 'FE_STREAM_TAIL_JOB_SUFFIX case=0'):
            with self.subTest(marker=marker), self.assertRaises(ValueError):
                check_positive('stream_tail', valid + '\n' + marker, {}, expected_seed=1)

    def test_stream_negative_rejects_undeclared_fe_markers(self):
        for suite in STREAM_NEW_NEGATIVES:
            valid = self.new_stream_negative_log(suite)
            for marker in ('FE_STREAM_TAIL_UNEXPECTED count=1', 'FE_AXI_STREAM_UNEXPECTED count=1',
                           'FE_OTHER status=0', ' FE_STREAM_TAIL_SCOPE seed=1', 'FE_STREAM_TAIL_SCOPE_SUFFIX seed=1'):
                with self.subTest(suite=suite, marker=marker), self.assertRaises(ValueError):
                    check_new_stream_negative(suite, valid + marker + '\n')

    def test_new_stream_audit_current_matrix_selectors_and_source_roles(self):
        self.assertEqual(len(SUITES), 32);self.assertEqual(len(NEGATIVES), 27)
        plan = planned_invocations(list(SUITES), [1, 7], 'batched')
        self.assertEqual(len(plan), 76);self.assertEqual(len({(r['suite'], r['seed']) for r in plan}), 64)
        for suite in STREAM_NEW_NEGATIVES:
            selector = 'CASE_ID=0' if suite == 'stream_transport' else 'TEST_CASE=-1'
            self.assertEqual(simulation_plusargs(suite, 7), ['SEED=7', selector])
            path, baseline, files = self.new_stream_fixture(suite);snapshot = Path(baseline['snapshot'])
            record = self.audit_memory(path, baseline, files)
            self.assertEqual(record['negative_invocations'], 1)
            self.assertEqual(record['verified_capabilities'], [dict(suite=suite, seed=seed,
                capabilities=CAPABILITY_POLICY[suite], invocation_count=1) for seed in (1, 7)])
            def trial(edit):
                report, contents = copy.deepcopy(baseline), dict(files);edit(report, contents)
                with self.assertRaises(ValueError):self.audit_memory(path, report, contents)
            def rewrite(report, contents, name, old, new):
                p = snapshot / name;contents[p] = contents[p].replace(old.encode(), new.encode())
                self.assertNotEqual(contents[p], files[p]);report['source_sha256'][name] = hashlib.sha256(contents[p]).hexdigest()
            tb = 'tb/v1/frontend/' + SUITES[suite][0] + '.sv'
            labels = ('FE_AXI_STREAM_CASE ', 'FE_AXI_STREAM_GROUP ', 'FE_AXI_STREAM_BOUNDARY ', 'FE_AXI_STREAM_COVER ', 'FE_AXI_STREAM_PASS ') if suite == 'stream_transport' else (
                'FE_STREAM_TAIL_SCOPE ', 'FE_STREAM_TAIL_JOB ', 'FE_STREAM_TAIL_TRAFFIC ', 'FE_STREAM_TAIL_STALL ', 'FE_STREAM_TAIL_FLOW ', 'FE_STREAM_CONTROL_TAIL_PASS ')
            for old in (*labels, STREAM_NEW_NEGATIVES[suite], '$value$plusargs', ' dut('):
                trial(lambda r, f, old=old:rewrite(r, f, tb, old, 'REMOVED'))
            for name in baseline['source_sha256']:
                if name.endswith(('.sv', '.svh')):trial(lambda r, f, name=name:r['source_sha256'].pop(name))
            trial(lambda r, f:rewrite(r, f, 'scripts/run_kws_fe_regression.py', repr(CAPABILITY_POLICY[suite]), '[]'))
            trial(lambda r, f:rewrite(r, f, 'scripts/run_kws_fe_regression.py', STREAM_NEW_NEGATIVES[suite], 'wrong checker'))
            trial(lambda r, f:rewrite(r, f, 'rtl/v1/frontend/kws_fe_axi_stream_job.sv', 'module kws_fe_axi_stream_job', 'module old_job'))
            if suite == 'stream_tail':
                for old in ('SHARE_WORKSPACE=1', 'SINGLE_SCRATCH=1', ".STREAM_PCM(1'b1)", 'kws_fe_axi_stream_job'):
                    trial(lambda r, f, old=old:rewrite(r, f, 'rtl/v1/frontend/kws_fe_axi_stream_top.sv', old, 'REMOVED'))
                for old in ('abi2_axil_adapter', 'kws_fe_csr', 'kws_fe_axi_stream_top'):
                    trial(lambda r, f, old=old:rewrite(r, f, 'rtl/v1/frontend/kws_fe_axil_stream_top.sv', old, 'REMOVED'))
            for index in (5, 6, 7):
                for change in ('missing', 'duplicate', 'wrong', 'extra'):
                    def command_edit(report, contents, index=index, change=change):
                        command = report['stages'][index]['command'];position = command.index('"' + selector + '"')
                        if change == 'missing':del command[position-1:position+1]
                        elif change == 'wrong':command[position] = '"' + selector.split('=')[0] + '=1"'
                        else:command.extend(['--testplusarg', '"' + (selector if change == 'duplicate' else 'MODE=0') + '"'])
                    trial(command_edit)
                for old, new in [(f' -testplusarg "{selector}"', ''), (f'"{selector}"', '"' + selector.split('=')[0] + '=1"'),
                                 ('"SEED=' + str(7 if index == 6 else 1) + '"', '"SEED=99"')]:
                    def log_edit(report, contents, index=index, old=old, new=new):
                        stage = report['stages'][index];p = Path(stage['log']);contents[p] = contents[p].replace(old.encode(), new.encode())
                        self.assertNotEqual(contents[p], files[p]);stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
                    trial(log_edit)
            profile = SUITES[suite][1]
            for asset in baseline['fixtures'][profile]['assets']:
                for directory in ('fixtures/' + profile, suite + '_7', 'negative_' + suite + '_bad_expect'):
                    trial(lambda r, f, directory=directory, asset=asset:f.update({path.parent / directory / asset:b'changed'}))
                def remove_asset(report, contents, asset=asset):
                    p = path.parent / 'fixtures' / profile / 'report.json';fr = json.loads(contents[p])
                    fr['assets' if profile == 'control' else 'files'].pop(asset)
                    contents[p] = json.dumps(fr).encode();report['fixtures'][profile]['assets'].pop(asset)
                    report['fixtures'][profile]['report_sha256'] = hashlib.sha256(contents[p]).hexdigest()
                trial(remove_asset)
            for key in (('packed_checks',) if suite == 'stream_tail' else ('waves', 'frames_per_job', 'feature_bytes_per_job')):
                def bad_metadata(report, contents, key=key):
                    p = path.parent / 'fixtures' / profile / 'report.json';fr = json.loads(contents[p]);fr[key] += 1
                    contents[p] = json.dumps(fr).encode();report['fixtures'][profile]['report_sha256'] = hashlib.sha256(contents[p]).hexdigest()
                trial(bad_metadata)
            def remove_negative(report, contents):
                report['negatives'].clear();report['stages'].pop();report['negative_invocations'] = 0
            trial(remove_negative)
            trial(lambda r, f:r['runs'][1].update(log=r['runs'][0]['log']))
            for old, new in ((STREAM_NEW_NEGATIVES[suite], 'unrelated checker'), (STREAM_NEW_NEGATIVES[suite], STREAM_NEW_NEGATIVES[suite] + ' wrong-byte')):
                def negative_edit(report, contents, old=old, new=new):
                    stage = report['stages'][7];p = Path(stage['log']);contents[p] = contents[p].replace(old.encode(), new.encode())
                    stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
                trial(negative_edit)
            runner = files[snapshot / 'scripts/run_kws_fe_regression.py']
            negatives, policy, _ = bind_closure_policy([record], runner)
            with self.assertRaisesRegex(ValueError, 'missing verified capabilities'):
                merge_records([dict(record, verified_capabilities=[])], [suite], [1, 7], negatives, policy)

    def test_new_stream_preserves_explicit_30_suite_historical_policy(self):
        policy = {suite: caps for suite, caps in PRE_ABORT_POLICY.items() if suite in STREAM_AXI_30}
        negatives = {key: target for key, target in PRE_ABORT_NEGATIVES.items() if key[0] in STREAM_AXI_30}
        self.assertEqual(len(policy), 30);self.assertEqual(len(negatives), 24)
        source = ('CAPABILITY_POLICY = ' + repr(policy) + '\ncases = '
            + repr([(suite, injection, target) for (suite, injection), target in negatives.items()]) + '\n').encode()
        self.assertEqual(frozen_capability_policy(source.decode()), policy)
        self.assertEqual(frozen_negative_cases(source.decode()), negatives)
        record = dict(passed=True, source_sha256={'rtl/v1/frontend/mock.sv': 'rtl',
            'scripts/run_kws_fe_regression.py': hashlib.sha256(source).hexdigest()}, runs=[('memory', 1), ('memory', 7)],
            negatives=[], verified_capabilities=[dict(suite='memory', seed=seed, capabilities=[], invocation_count=1) for seed in (1, 7)])
        with self.assertRaisesRegex(ValueError, 'current capability policy'):bind_closure_policy([record], source)
        bound_negatives, bound_policy, _ = bind_closure_policy([record], source, historical=True)
        result = merge_records([record], ['memory'], [1, 7], bound_negatives, bound_policy, historical=True)
        self.assertEqual(result['closure_scope'], 'historical');self.assertFalse(result['full_current_validation_matrix'])

    def test_stream_transport_v2_pack_x_source_contract(self):
        path, baseline, files = self.new_stream_fixture('stream_transport')
        name = 'tb/v1/frontend/kws_fe_axi_stream_job_tb.sv';p = Path(baseline['snapshot']) / name
        for old in ("fd<=(f_mode!=0&&feature_saved==f_fault_byte)?8'hxx:", "if(fd!==8'hxx)",
                    "if(m_axi_wvalid&&(m_axi_wstrb===8'h00)&&(m_axi_wdata!==64'd0))", 'f_fault_byte=mode==0?8:15;'):
            report, contents = copy.deepcopy(baseline), dict(files)
            contents[p] = contents[p].replace(old.encode(), b'REMOVED')
            report['source_sha256'][name] = hashlib.sha256(contents[p]).hexdigest()
            with self.subTest(proof=old), self.assertRaises(ValueError):self.audit_memory(path, report, contents)

    def test_stream_transport_v1_history_not_upgraded_to_v2(self):
        path, report, files = self.new_stream_fixture('stream_transport', include_pack_x=False)
        record = self.audit_memory(path, report, files)
        self.assertEqual(record['verified_capabilities'], [dict(suite='stream_transport', seed=seed,
            capabilities=['stream_transport_matrix_v1'], invocation_count=1) for seed in (1, 7)])
        runner = files[Path(report['snapshot']) / 'scripts/run_kws_fe_regression.py']
        with self.assertRaisesRegex(ValueError, 'current capability policy'):bind_closure_policy([record], runner)
        negatives, policy, _ = bind_closure_policy([record], runner, historical=True)
        merged = merge_records([record], ['stream_transport'], [1, 7], negatives, policy, historical=True)
        self.assertEqual(merged['closure_scope'], 'historical');self.assertFalse(merged['full_current_validation_matrix'])
        with self.assertRaisesRegex(ValueError, 'missing verified capabilities'):
            merge_records([record], ['stream_transport'], [1, 7], negatives, CAPABILITY_POLICY)
        old_log = independent_stream_log('stream_transport', include_pack_x=False)
        self.assertEqual(check_positive('stream_transport', old_log, {}, expected_seed=1, require_stream_pack_x=False), STREAM_TRANSPORT_V1_PASS)
        with self.assertRaises(ValueError):check_positive('stream_transport', old_log, {}, expected_seed=1)
        with self.assertRaises(ValueError):check_positive('stream_transport', independent_stream_log('stream_transport'), {}, expected_seed=1, require_stream_pack_x=False)
        # A rehashed old snapshot may not claim the new capability without the
        # new frozen source proof and all sixty exact per-case log records.
        mutated, contents = copy.deepcopy(report), dict(files)
        name = 'scripts/run_kws_fe_regression.py';p = Path(report['snapshot']) / name
        contents[p] = contents[p].replace(b"['stream_transport_matrix_v1']", repr(CAPABILITY_POLICY['stream_transport']).encode())
        mutated['source_sha256'][name] = hashlib.sha256(contents[p]).hexdigest()
        with self.assertRaises(ValueError):self.audit_memory(path, mutated, contents)

    @staticmethod
    def stream_axi_log(suite, seed=1):
        return '\n'.join(line.format(seed=seed) for line in AXI_STREAM_EXPECTED[suite])

    @staticmethod
    def stream_axi_negative_log(suite, injection):
        lines = [AXI_STREAM_EXPECTED[suite][0]]
        if suite == 'stream_axi_abort':
            lines.append(AXI_STREAM_EXPECTED[suite][1])
        return '\n'.join([*lines, 'Fatal: ' + AXI_STREAM_NEGATIVES[suite][injection]])

    @classmethod
    def stream_axi_fixture(cls, suite):
        path, report, files = cls.stream_extension_fixture('local_stream_fault')
        root, snapshot = path.parent, Path(report['snapshot'])
        def put(p, text):
            files[p] = text.encode();return hashlib.sha256(files[p]).hexdigest()
        sources = report['source_sha256'];sources.pop('tb/v1/frontend/kws_fe_local_stream_fault_tb.sv')
        additions = {
            'rtl/v1/frontend/kws_fe_axi_stream_top.sv': "module kws_fe_axi_stream_top #(parameter bit SHARE_WORKSPACE=1,parameter bit SINGLE_SCRATCH=1); kws_fe_axi_stream_job transport(); kws_fe_local_top #(.STREAM_PCM(1'b1)) core(); endmodule",
            'rtl/v1/frontend/kws_fe_axi_stream_job.sv': 'module kws_fe_axi_stream_job; endmodule',
            'tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh': 'module kws_fe_inplace_lifetime_checker; endmodule\n// FE_INPLACE lifetime oracle mismatch',
            'tb/v1/frontend/kws_fe_axi_stream_tb.sv': 'module kws_fe_axi_stream_tb; kws_fe_axi_stream_top dut(); kws_fe_inplace_lifetime_checker lifetime(); endmodule\n'
                + '`include "tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh"\n// ' + cls.stream_axi_log(suite)
                + '\n// FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE',
        }
        for name, content in additions.items():
            sources[name] = put(snapshot / name, content)
        runner = 'scripts/run_kws_fe_regression.py'
        sources[runner] = put(snapshot / runner,
            'COMPILE_SOURCE_FORMAT = ' + repr(COMPILE_SOURCE_FORMAT) + '\n# --workspace-abort-mode\n'
            + 'CAPABILITY_POLICY = ' + repr(CAPABILITY_POLICY) + '\ncases = '
            + repr([(suite, injection, target) for injection, target in AXI_STREAM_NEGATIVES[suite].items()]) + '\n')
        assets = {name: '0000\n' for name in ('program.mem', 'pcm.mem', 'job_features.mem')}
        assets['job_counts.mem'] = '0000000c\n00000065\n00000fc8\n'
        hashes = {name: put(root / 'fixtures/job' / name, content) for name, content in assets.items()}
        fixture_hash = put(root / 'fixtures/job/report.json', json.dumps(dict(passed=True, checkpoint_sha256=CHECKPOINT,
            files=hashes, sources={}, waves=12, frames_per_job=101, feature_bytes_per_job=4040)))
        report.update(fixtures={'job': dict(report_sha256=fixture_hash, assets=hashes)}, suites=[suite],
            stages=report['stages'][:3], runs=[], negatives=[], negative_invocations=len(AXI_STREAM_NEGATIVES[suite]))
        def stage(name, command, log, directory=root):
            logfile = directory / (name + '.log')
            report['stages'].append(dict(stage=name, command=command, cwd=str(directory), log=str(logfile),
                sha256=put(logfile, log), timeout=False, exit_code=0))
        hdl = [snapshot / name for name in sources if name.endswith('.sv')]
        response = root / 'compile_sources.f'
        report['compile_response'] = dict(format=COMPILE_SOURCE_FORMAT, path=str(response),
            sha256=put(response, compile_response_text(hdl, snapshot)), sources=[p.as_posix() for p in hdl])
        stage('compile', ['xvlog.bat', '--sv', '--include', str(snapshot), '--file', str(response)],
              '\n'.join(f'Analyzing SystemVerilog file "{p}"' for p in hdl))
        elab = ['kws_fe_axi_stream_tb', '--snapshot', suite, '--timescale', '1ns/1ps', '--mt', 'off']
        stage('elab_' + suite, ['xelab.bat', *elab], 'Running: /tools/xelab.exe ' + ' '.join(elab)
              + '\nBuilt simulation snapshot ' + suite + '\n')
        for seed, injection in [(1, None), (7, None), *[(1, key) for key in AXI_STREAM_NEGATIVES[suite]]]:
            values = simulation_plusargs(suite, seed, injection=injection)
            command = ['xsim.bat', suite, '--R', '--onerror', 'quit', '--onfinish', 'quit',
                       '--nosignalhandlers', '--sv_seed', str(seed)]
            for value in values:command += ['--testplusarg', f'"{value}"']
            startup = '# xsim {' + suite + '}' + ''.join(f' -testplusarg "{value}"' for value in values)
            startup += f' -autoloadwcfg -runall -onfinish quit -onerror quit -nosignalhandlers -sv_seed {seed}\n'
            if injection:
                directory = root / ('negative_' + suite + '_' + injection.lower())
                target = AXI_STREAM_NEGATIVES[suite][injection]
                stage('negative', command, startup + cls.stream_axi_negative_log(suite, injection) + '\n', directory)
                report['negatives'].append(dict(suite=suite, injection=injection, expected=target,
                    case_id=None, bridge=False, passed=True, directory=str(directory)))
            else:
                directory = root / f'{suite}_{seed}'
                stage('run', command, startup + cls.stream_axi_log(suite, seed) + '\n', directory)
                report['runs'].append(dict(suite=suite, seed=seed, case_id=None, bridge=False, passed=True,
                    marker=AXI_STREAM_EXPECTED[suite][-1], log=str(directory / 'run.log')))
            for name, content in assets.items():put(directory / name, content)
        return path, report, files

    def test_stream_axi_modes_exact_markers_job_order_and_flow(self):
        for suite in AXI_STREAM_EXPECTED:
            valid = self.stream_axi_log(suite)
            self.assertEqual(check_positive(suite, valid, {}, expected_seed=1), AXI_STREAM_EXPECTED[suite][-1])
            check_positive(suite, self.stream_axi_log(suite, 7), {}, expected_seed=7)
            for line in valid.splitlines():
                for broken in (valid.replace(line, '', 1), valid + '\n' + line):
                    with self.subTest(suite=suite, line=line), self.assertRaises(ValueError):
                        check_positive(suite, broken, {}, expected_seed=1)
                for match in re.finditer(r'\b(\w+)=([0-9]+)(?= |$)', line):
                    if match[1] in ('credit_stalls', 'read_compute_overlap', 'local_read_overlap'):
                        replacement = '0'
                    else:replacement = str(int(match[2]) + 1)
                    changed = line[:match.start(2)] + replacement + line[match.end(2):]
                    with self.subTest(suite=suite, field=match[1]), self.assertRaises(ValueError):
                        check_positive(suite, valid.replace(line, changed, 1), {}, expected_seed=1)
            for changed in (valid.replace('waves=8,9', 'waves=9,8'), valid.replace('wave=9', 'wave=8'),
                            valid.replace('kind=success', 'kind=cancel'), valid.replace('scope=unused', 'scope=unused') + '\nFE_EXTRA_PASS x=1'):
                with self.assertRaises(ValueError):check_positive(suite, changed, {}, expected_seed=1)
            for seed in (None, True, 0, 7):
                with self.assertRaises(ValueError):check_positive(suite, valid, {}, expected_seed=seed)
            for case_id, bridge in ((1, False), (None, True)):
                with self.assertRaises(ValueError):check_positive(suite, valid, {}, expected_seed=1, workspace_case=case_id, workspace_bridge=bridge)
            other = 'stream_axi_abort' if suite == 'stream_axi' else 'stream_axi'
            with self.assertRaises(ValueError):check_positive(suite, self.stream_axi_log(other), {}, expected_seed=1)
            first, second = AXI_STREAM_EXPECTED[suite][1:3]
            with self.assertRaises(ValueError):check_positive(suite, valid.replace(first + '\n' + second, second + '\n' + first), {}, expected_seed=1)

    def test_stream_axi_negatives_and_recovery_boundary(self):
        for suite, negatives in AXI_STREAM_NEGATIVES.items():
            for injection, target in negatives.items():
                log = self.stream_axi_negative_log(suite, injection)
                check_negative(log, target);check_stream_axi_negative(suite, log, injection)
                scope = AXI_STREAM_EXPECTED[suite][0]
                for broken in (log.replace(scope, ''), log + '\n' + scope,
                               log.replace('initial_resets=1', 'initial_resets=2'), log.replace('mode=0', 'mode=1') if suite == 'stream_axi' else log.replace('mode=1', 'mode=0'),
                               log + '\nFE_AXI_STREAM_LIFETIME bad=1'):
                    with self.assertRaises(ValueError):check_stream_axi_negative(suite, broken, injection)
                if injection == 'CORRUPT_FEATURE':
                    with self.assertRaises(ValueError):check_negative(log.replace(target, target + ' wrong-byte'), target)
            if suite == 'stream_axi_abort':
                log = self.stream_axi_negative_log(suite, 'CORRUPT_FEATURE');first = AXI_STREAM_EXPECTED[suite][1]
                for broken in (log.replace(first, ''), log + '\n' + first, log.replace('PCM=260', 'PCM=261'),
                               log.replace('kind=cancel', 'kind=success'), log.replace('wave=8', 'wave=9')):
                    with self.assertRaises(ValueError):check_stream_axi_negative(suite, broken, 'CORRUPT_FEATURE')
                with self.assertRaises(ValueError):check_stream_axi_negative(suite, log, 'BAD_LIFETIME')

    def test_stream_axi_audit_current_matrix_and_mode_argv(self):
        self.assertEqual(len(STREAM_AXI_30), 30)
        self.assertEqual(len([key for key in PRE_ABORT_NEGATIVES if key[0] in STREAM_AXI_30]), 24)
        plan = planned_invocations(sorted(STREAM_AXI_30), [1, 7], 'batched')
        self.assertEqual(len(plan), 72);self.assertEqual(len({(r['suite'], r['seed']) for r in plan}), 60)
        for suite in AXI_STREAM_EXPECTED:
            mode = int(suite == 'stream_axi_abort')
            self.assertEqual(SUITES[suite], ('kws_fe_axi_stream_tb', 'job'))
            self.assertEqual(simulation_plusargs(suite, 7), ['SEED=7', f'MODE={mode}'])
            path, report, files = self.stream_axi_fixture(suite)
            record = self.audit_memory(path, report, files)
            self.assertEqual(record['verified_capabilities'], [dict(suite=suite, seed=seed,
                capabilities=CAPABILITY_POLICY[suite], invocation_count=1) for seed in (1, 7)])
            self.assertEqual(record['negative_invocations'], len(AXI_STREAM_NEGATIVES[suite]))
            for change in ('missing', 'flip', 'duplicate', 'extra_case', 'extra_mode'):
                mutated = copy.deepcopy(report);command = mutated['stages'][5]['command'];index = command.index(f'"MODE={mode}"')
                if change == 'missing':del command[index-1:index+1]
                elif change == 'flip':command[index] = f'"MODE={1-mode}"'
                elif change == 'duplicate':command += ['--testplusarg', f'"MODE={mode}"']
                elif change == 'extra_case':command += ['--testplusarg', '"TEST_CASE=1"']
                else:command += ['--testplusarg', f'"MODE={1-mode}"']
                with self.subTest(change=change), self.assertRaises(ValueError):self.audit_memory(path, mutated, files)
            for old, new in [(f' -testplusarg "MODE={mode}"', ''), (f'"MODE={mode}"', f'"MODE={1-mode}"'),
                             (f' -testplusarg "MODE={mode}"', f' -testplusarg "MODE={mode}" -testplusarg "MODE={mode}"'),
                             ('seed=1', 'seed=7'), ('"SEED=1"', '"SEED=7"')]:
                mutated, contents = copy.deepcopy(report), dict(files);stage = mutated['stages'][5];p = Path(stage['log'])
                contents[p] = contents[p].replace(old.encode(), new.encode());self.assertNotEqual(contents[p], files[p])
                stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
                with self.assertRaises(ValueError):self.audit_memory(path, mutated, contents)

    def test_stream_axi_audit_frozen_roles_include_fixture_capability(self):
        for suite in AXI_STREAM_EXPECTED:
            path, baseline, files = self.stream_axi_fixture(suite);snapshot = Path(baseline['snapshot'])
            def trial(edit):
                report, contents = copy.deepcopy(baseline), dict(files);edit(report, contents)
                with self.assertRaises(ValueError):self.audit_memory(path, report, contents)
            def rewrite(report, contents, name, old, new):
                p = snapshot / name;contents[p] = contents[p].replace(old.encode(), new.encode())
                self.assertNotEqual(contents[p], files[p]);report['source_sha256'][name] = hashlib.sha256(contents[p]).hexdigest()
            for name in baseline['source_sha256']:
                if name.endswith(('.sv', '.svh')):trial(lambda r, f, name=name:r['source_sha256'].pop(name))
            tb = 'tb/v1/frontend/kws_fe_axi_stream_tb.sv';top = 'rtl/v1/frontend/kws_fe_axi_stream_top.sv'
            helper = 'tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh'
            for old, new in [('kws_fe_axi_stream_top dut', 'kws_fe_axi_top dut'), ('kws_fe_inplace_lifetime_checker lifetime', 'mock_checker lifetime'),
                             ('`include "' + helper + '"', '// removed include')]:
                trial(lambda r, f, old=old, new=new:rewrite(r, f, tb, old, new))
            for prefix in ('PASS', 'SCOPE', 'JOB', 'FLOW', 'LIFETIME'):
                trial(lambda r, f, prefix=prefix:rewrite(r, f, tb, 'FE_AXI_STREAM_' + prefix, 'REMOVED'))
            for old in ('SHARE_WORKSPACE=1', 'SINGLE_SCRATCH=1', ".STREAM_PCM(1'b1)", 'kws_fe_axi_stream_job'):
                trial(lambda r, f, old=old:rewrite(r, f, top, old, old.replace('=1', '=0').replace("1'b1", "1'b0").replace('kws_fe_axi_stream_job', 'legacy_transport')))
            trial(lambda r, f:rewrite(r, f, helper, 'FE_INPLACE lifetime oracle mismatch', 'REMOVED'))
            trial(lambda r, f:rewrite(r, f, 'scripts/run_kws_fe_regression.py', repr(CAPABILITY_POLICY[suite]), '[]'))
            for asset in ('program.mem', 'pcm.mem', 'job_counts.mem', 'job_features.mem'):
                def remove_asset(report, contents, asset=asset):
                    p = path.parent / 'fixtures/job/report.json';fixture = json.loads(contents[p]);fixture['files'].pop(asset)
                    contents[p] = json.dumps(fixture).encode();report['fixtures']['job']['assets'].pop(asset)
                    report['fixtures']['job']['report_sha256'] = hashlib.sha256(contents[p]).hexdigest()
                trial(remove_asset)
                for directory in ('fixtures/job', suite + '_7', 'negative_' + suite + '_corrupt_feature'):
                    trial(lambda r, f, directory=directory, asset=asset:f.update({path.parent / directory / asset:b'changed\n'}))
            for key in ('waves', 'frames_per_job', 'feature_bytes_per_job'):
                def bad_metadata(report, contents, key=key):
                    p = path.parent / 'fixtures/job/report.json';fixture = json.loads(contents[p]);fixture[key] += 1
                    contents[p] = json.dumps(fixture).encode();report['fixtures']['job']['report_sha256'] = hashlib.sha256(contents[p]).hexdigest()
                trial(bad_metadata)
            def remove_negative(report, contents):
                report['negatives'].pop();report['stages'].pop();report['negative_invocations'] -= 1
            trial(remove_negative)
            trial(lambda r, f:r['runs'][1].update(log=r['runs'][0]['log']))

    def test_stream_axi_negative_audit_startup_recovery_and_helper_escape(self):
        for suite in AXI_STREAM_EXPECTED:
            path, baseline, files = self.stream_axi_fixture(suite);snapshot = Path(baseline['snapshot'])
            mode = int(suite == 'stream_axi_abort')
            def reject(report, contents):
                with self.assertRaises(ValueError):self.audit_memory(path, report, contents)
            for index in range(7, len(baseline['stages'])):
                for old, new in [(f'"MODE={mode}"', f'"MODE={1-mode}"'), ('"SEED=1"', '"SEED=7"'),
                                 ('initial_resets=1', 'initial_resets=2'), ('waves=8,9', 'waves=9,8')]:
                    report, contents = copy.deepcopy(baseline), dict(files);stage = report['stages'][index];p = Path(stage['log'])
                    contents[p] = contents[p].replace(old.encode(), new.encode());self.assertNotEqual(contents[p], files[p])
                    stage['sha256'] = hashlib.sha256(contents[p]).hexdigest();reject(report, contents)
                for selector in (f'MODE={mode}', 'SEED=1', 'TEST_CASE=1'):
                    report = copy.deepcopy(baseline)
                    report['stages'][index]['command'] += ['--testplusarg', f'"{selector}"']
                    reject(report, files)
            if suite == 'stream_axi_abort':
                for old, new in [(AXI_STREAM_EXPECTED[suite][1], ''), ('PCM=260', 'PCM=261'), ('wave=8', 'wave=9')]:
                    report, contents = copy.deepcopy(baseline), dict(files);stage = report['stages'][7];p = Path(stage['log'])
                    contents[p] = contents[p].replace(old.encode(), new.encode());stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
                    reject(report, contents)
            report, contents = copy.deepcopy(baseline), dict(files)
            tb = 'tb/v1/frontend/kws_fe_axi_stream_tb.sv';p = snapshot / tb
            outside = path.parent / 'outside_helper.svh'
            contents[outside] = contents[snapshot / 'tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh']
            contents[p] = contents[p].replace(b'"tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh"',
                                              ('"' + outside.as_posix() + '"').encode())
            report['source_sha256'][tb] = hashlib.sha256(contents[p]).hexdigest();reject(report, contents)
            record = self.audit_memory(path, baseline, files)
            runner = files[snapshot / 'scripts/run_kws_fe_regression.py']
            negatives, policy, _ = bind_closure_policy([record], runner)
            with self.assertRaisesRegex(ValueError, 'missing verified capabilities'):
                merge_records([dict(record, verified_capabilities=[])], [suite], [1, 7], negatives, policy)

    def test_stream_axi_extension_preserves_explicit_28_suite_historical_policy(self):
        policy = {suite: caps for suite, caps in PRE_ABORT_POLICY.items() if suite in STREAM_CONTROL_28}
        negatives = {key: target for key, target in PRE_ABORT_NEGATIVES.items() if key[0] in STREAM_CONTROL_28}
        self.assertEqual(len(policy), 28);self.assertEqual(len(negatives), 21)
        source = ('CAPABILITY_POLICY = ' + repr(policy) + '\ncases = '
                  + repr([(suite, injection, target) for (suite, injection), target in negatives.items()]) + '\n').encode()
        self.assertEqual(frozen_capability_policy(source.decode()), policy)
        self.assertEqual(frozen_negative_cases(source.decode()), negatives)
        record = dict(passed=True, source_sha256={'rtl/v1/frontend/mock.sv': 'rtl',
            'scripts/run_kws_fe_regression.py': hashlib.sha256(source).hexdigest()},
            runs=[('memory', 1), ('memory', 7)], negatives=[],
            verified_capabilities=[dict(suite='memory', seed=seed, capabilities=[], invocation_count=1) for seed in (1, 7)])
        with self.assertRaisesRegex(ValueError, 'current capability policy'):bind_closure_policy([record], source)
        bound_negatives, bound_policy, _ = bind_closure_policy([record], source, historical=True)
        result = merge_records([record], ['memory'], [1, 7], bound_negatives, bound_policy, historical=True)
        self.assertEqual(result['closure_scope'], 'historical')
        self.assertFalse(result['full_current_validation_matrix'])

    @staticmethod
    def stream_extension_log(suite, seed=1):
        if suite == 'local_stream_fault':
            return '\n'.join([*STREAM_FAULT_CASES,
                f'FE_LOCAL_STREAM_FAULT_COVER seed={seed} request_stalls=123 begin_blocks=8 held_done=12', STREAM_FAULT_PASS])
        return f'FE_STREAM_CONTROL_COVER seed={seed} scope=axil_early_exit\n' + STREAM_CONTROL_PASS

    @classmethod
    def stream_extension_fixture(cls, suite):
        path, report, files = cls.pcm_ring_fixture()
        root, snapshot = path.parent, Path(report['snapshot'])
        def put(p, text):
            files[p] = text.encode()
            return hashlib.sha256(files[p]).hexdigest()
        sources = report['source_sha256']
        sources.pop('tb/v1/frontend/kws_fe_pcm_ring_tb.sv')
        additions = {
            'rtl/v1/frontend/kws_fe_local_top.sv': 'module kws_fe_local_top #(parameter bit STREAM_PCM=0); kws_fe_pcm_ring samples(); endmodule',
            'rtl/kws/frontend/kws_fe_shared_mul.sv': 'module kws_fe_shared_mul; endmodule',
            'rtl/kws/frontend/kws_fe_sram_sp.sv': 'module kws_fe_sram_sp; endmodule',
        }
        if suite == 'stream_control':
            additions.update({
                'rtl/v1/frontend/kws_fe_axil_stream_top.sv': 'module kws_fe_axil_stream_top; abi2_axil_adapter adapter(); kws_fe_csr csr(); kws_fe_axi_stream_top core(); endmodule',
                'rtl/v1/frontend/kws_fe_axi_stream_top.sv': "module kws_fe_axi_stream_top; kws_fe_axi_stream_job transport(); kws_fe_local_top #(.STREAM_PCM(1'b1)) core(); endmodule",
                'rtl/v1/frontend/kws_fe_axi_stream_job.sv': 'module kws_fe_axi_stream_job; endmodule',
                'rtl/v1/frontend/kws_fe_csr.sv': 'module kws_fe_csr; endmodule',
                'rtl/kws/control/abi2_axil_adapter.sv': 'module abi2_axil_adapter; endmodule',
            })
        top, profile = SUITES[suite]
        instance = ("kws_fe_local_top #(.STREAM_PCM(1'b1)) dut(); kws_fe_sram_sp mem();"
                    if suite == 'local_stream_fault' else 'kws_fe_axil_stream_top dut();')
        additions['tb/v1/frontend/' + top + '.sv'] = ('module ' + top + '; ' + instance + ' endmodule\n// '
            + cls.stream_extension_log(suite) + '\n// ' + '\n// '.join(STREAM_EXTENSION_NEGATIVES[suite].values()))
        for name, content in additions.items():
            sources[name] = put(snapshot / name, content)
        runner = 'scripts/run_kws_fe_regression.py'
        sources[runner] = put(snapshot / runner,
            'COMPILE_SOURCE_FORMAT = ' + repr(COMPILE_SOURCE_FORMAT) + '\n# --workspace-abort-mode\n'
            + 'CAPABILITY_POLICY = ' + repr(CAPABILITY_POLICY) + '\ncases = '
            + repr([(suite, injection, target) for injection, target in STREAM_EXTENSION_NEGATIVES[suite].items()]) + '\n')
        assets = {'program.mem': '0000\n'} if profile == 'job' else {'hamming.mem': '0000\n'}
        hashes = {name: put(root / 'fixtures' / profile / name, content) for name, content in assets.items()}
        fixture_hash = put(root / 'fixtures' / profile / 'report.json', json.dumps(dict(passed=True,
            checkpoint_sha256=CHECKPOINT, files=hashes, sources={})))
        report.update(fixtures={profile: dict(report_sha256=fixture_hash, assets=hashes)}, suites=[suite],
            stages=report['stages'][:3], runs=[], negatives=[], negative_invocations=len(STREAM_EXTENSION_NEGATIVES[suite]))
        def stage(name, command, log, directory=root):
            logfile = directory / (name + '.log')
            report['stages'].append(dict(stage=name, command=command, cwd=str(directory), log=str(logfile),
                sha256=put(logfile, log), timeout=False, exit_code=0))
        hdl = [snapshot / name for name in sources if name.endswith('.sv')]
        response = root / 'compile_sources.f'
        report['compile_response'] = dict(format=COMPILE_SOURCE_FORMAT, path=str(response),
            sha256=put(response, compile_response_text(hdl, snapshot)), sources=[p.as_posix() for p in hdl])
        stage('compile', ['xvlog.bat', '--sv', '--include', str(snapshot), '--file', str(response)],
              '\n'.join(f'Analyzing SystemVerilog file "{p}"' for p in hdl))
        elab = [top, '--snapshot', suite, '--timescale', '1ns/1ps', '--mt', 'off']
        stage('elab_' + suite, ['xelab.bat', *elab], 'Running: /tools/xelab.exe ' + ' '.join(elab)
              + '\nBuilt simulation snapshot ' + suite + '\n')
        for seed, injection in [(1, None), (7, None), *[(1, key) for key in STREAM_EXTENSION_NEGATIVES[suite]]]:
            values = simulation_plusargs(suite, seed, injection=injection)
            command = ['xsim.bat', suite, '--R', '--onerror', 'quit', '--onfinish', 'quit',
                       '--nosignalhandlers', '--sv_seed', str(seed)]
            for value in values:
                command += ['--testplusarg', f'"{value}"']
            startup = '# xsim {' + suite + '}' + ''.join(f' -testplusarg "{value}"' for value in values)
            startup += f' -autoloadwcfg -runall -onfinish quit -onerror quit -nosignalhandlers -sv_seed {seed}\n'
            if injection:
                directory = root / ('negative_' + suite + '_' + injection.lower())
                target = STREAM_EXTENSION_NEGATIVES[suite][injection]
                stage('negative', command, startup + 'Fatal: ' + target + '\n', directory)
                report['negatives'].append(dict(suite=suite, injection=injection, expected=target, case_id=None,
                    bridge=False, passed=True, directory=str(directory)))
            else:
                directory = root / f'{suite}_{seed}'
                stage('run', command, startup + cls.stream_extension_log(suite, seed) + '\n', directory)
                report['runs'].append(dict(suite=suite, seed=seed, case_id=None, bridge=False, passed=True,
                    marker=STREAM_FAULT_PASS if suite == 'local_stream_fault' else STREAM_CONTROL_PASS,
                    log=str(directory / 'run.log')))
            for name, content in assets.items():
                put(directory / name, content)
        return path, report, files

    def test_stream_extensions_marker_fields_cases_seed_scope(self):
        for suite in STREAM_EXTENSION_NEGATIVES:
            valid = self.stream_extension_log(suite)
            marker = STREAM_FAULT_PASS if suite == 'local_stream_fault' else STREAM_CONTROL_PASS
            self.assertEqual(check_positive(suite, valid, {}, expected_seed=1), marker)
            check_positive(suite, self.stream_extension_log(suite, 7), {}, expected_seed=7)
            fixed = [marker] + (STREAM_FAULT_CASES if suite == 'local_stream_fault' else [])
            for line in fixed:
                for match in re.finditer(r'=([0-9]+)(?= |$)', line):
                    broken = line[:match.start(1)] + str(int(match[1]) + 1) + line[match.end(1):]
                    with self.subTest(suite=suite, field=match.group()), self.assertRaises(ValueError):
                        check_positive(suite, valid.replace(line, broken, 1), {}, expected_seed=1)
            for line in valid.splitlines():
                for broken in (valid.replace(line, '', 1), valid + '\n' + line):
                    with self.subTest(suite=suite, line=line), self.assertRaises(ValueError):
                        check_positive(suite, broken, {}, expected_seed=1)
            for seed in (None, True, 7):
                with self.assertRaises(ValueError):
                    check_positive(suite, valid, {}, expected_seed=seed)
        for old, new in [('request_stalls=123', 'request_stalls=0'), ('begin_blocks=8', 'begin_blocks=7'),
                         ('held_done=12', 'held_done=11')]:
            with self.assertRaises(ValueError):
                check_positive('local_stream_fault', self.stream_extension_log('local_stream_fault').replace(old, new), {}, expected_seed=1)
        with self.assertRaises(ValueError):
            check_positive('stream_control', self.stream_extension_log('stream_control').replace('axil_early_exit', 'numeric_full_job'), {}, expected_seed=1)
        reordered = self.stream_extension_log('local_stream_fault').replace(STREAM_FAULT_CASES[0] + '\n' + STREAM_FAULT_CASES[1],
                                                                          STREAM_FAULT_CASES[1] + '\n' + STREAM_FAULT_CASES[0])
        with self.assertRaises(ValueError):
            check_positive('local_stream_fault', reordered, {}, expected_seed=1)

    def test_stream_extensions_precise_negatives(self):
        for suite, cases in STREAM_EXTENSION_NEGATIVES.items():
            for injection, expected in cases.items():
                self.assertEqual(NEGATIVES[suite, injection], expected)
                check_negative('Fatal: ' + expected + '\n', expected)
                for broken in ('Fatal: ' + expected + ' wrong-target\n', 'Fatal: unrelated assertion\n',
                               'Fatal: ' + expected.replace('case=3', 'case=4').replace('address=900', 'address=904'),
                               'Fatal: ' + expected + '\nFE_WRONG_PASS count=1\n'):
                    with self.subTest(suite=suite, injection=injection, log=broken), self.assertRaises(ValueError):
                        check_negative(broken, expected)

    def test_stream_extensions_audit_and_current_matrix(self):
        self.assertEqual(len(STREAM_CONTROL_28), 28)
        self.assertEqual(len([key for key in PRE_ABORT_NEGATIVES if key[0] in STREAM_CONTROL_28]), 21)
        plan = planned_invocations(sorted(STREAM_CONTROL_28), [1, 7], 'batched')
        self.assertEqual(len(plan), 68)
        self.assertEqual(len({(item['suite'], item['seed']) for item in plan}), 56)
        self.assertEqual(SUITES['local_stream_fault'][1], 'job')
        self.assertEqual(SUITES['stream_control'][1], 'base')
        for suite in STREAM_EXTENSION_NEGATIVES:
            path, report, files = self.stream_extension_fixture(suite)
            record = self.audit_memory(path, report, files)
            self.assertEqual(record['runs'], [(suite, 1), (suite, 7)])
            self.assertEqual(record['negative_invocations'], len(STREAM_EXTENSION_NEGATIVES[suite]))
            self.assertEqual(record['verified_capabilities'], [dict(suite=suite, seed=seed,
                capabilities=CAPABILITY_POLICY[suite], invocation_count=1) for seed in (1, 7)])
            runner = files[Path(report['snapshot']) / 'scripts/run_kws_fe_regression.py']
            negatives, policy, _ = bind_closure_policy([record], runner)
            result = merge_records([record], [suite], [1, 7], negatives, policy)
            self.assertFalse(result['full_current_validation_matrix'])
            with self.assertRaisesRegex(ValueError, 'missing verified capabilities'):
                merge_records([dict(record, verified_capabilities=[])], [suite], [1, 7], negatives, policy)

    def test_stream_extensions_audit_rejects_identity_policy_and_fixture_drift(self):
        for suite in STREAM_EXTENSION_NEGATIVES:
            path, baseline, files = self.stream_extension_fixture(suite)
            snapshot = Path(baseline['snapshot'])
            def trial(edit):
                report, contents = copy.deepcopy(baseline), dict(files)
                edit(report, contents)
                with self.assertRaises(ValueError):
                    self.audit_memory(path, report, contents)
            def rewrite_source(report, contents, name, old, new):
                p = snapshot / name;contents[p] = contents[p].replace(old.encode(), new.encode())
                self.assertNotEqual(contents[p], files[p])
                report['source_sha256'][name] = hashlib.sha256(contents[p]).hexdigest()
            trial(lambda r, f: r['runs'][1].update(log=r['runs'][0]['log']))
            for name in baseline['source_sha256']:
                if name.endswith(('.sv', '.svh')):
                    trial(lambda r, f, name=name: r['source_sha256'].pop(name))
            def remove_negative(report, contents):
                report['negatives'].pop();report['stages'].pop();report['negative_invocations'] -= 1
            trial(remove_negative)
            profile = SUITES[suite][1];asset = 'program.mem' if profile == 'job' else 'hamming.mem'
            for directory in ('fixtures/' + profile, suite + '_7', 'negative_' + suite + '_bad_expect'):
                trial(lambda r, f, directory=directory: f.update({path.parent / directory / asset: b'changed\n'}))
            tb = 'tb/v1/frontend/' + SUITES[suite][0] + '.sv'
            for line in self.stream_extension_log(suite).splitlines():
                prefix = line.split()[0] + ' '
                trial(lambda r, f, prefix=prefix: rewrite_source(r, f, tb, prefix, 'REMOVED '))
            for expected in STREAM_EXTENSION_NEGATIVES[suite].values():
                trial(lambda r, f, expected=expected: rewrite_source(r, f, tb, expected, 'REMOVED'))
            trial(lambda r, f: rewrite_source(r, f, 'scripts/run_kws_fe_regression.py',
                                             repr(CAPABILITY_POLICY[suite]), '[]'))
            def remove_frozen_negative(report, contents):
                name = 'scripts/run_kws_fe_regression.py';p = snapshot / name
                remaining = list(STREAM_EXTENSION_NEGATIVES[suite].items())[1:]
                contents[p] = ('COMPILE_SOURCE_FORMAT = ' + repr(COMPILE_SOURCE_FORMAT)
                    + '\n# --workspace-abort-mode\nCAPABILITY_POLICY = ' + repr(CAPABILITY_POLICY)
                    + '\ncases = ' + repr([(suite, key, value) for key, value in remaining]) + '\n').encode()
                report['source_sha256'][name] = hashlib.sha256(contents[p]).hexdigest()
            trial(remove_frozen_negative)
            if suite == 'local_stream_fault':
                trial(lambda r, f: rewrite_source(r, f, tb, ".STREAM_PCM(1'b1)", ".STREAM_PCM(1'b0)"))
                trial(lambda r, f: rewrite_source(r, f, tb, 'kws_fe_sram_sp', 'mock_memory'))
                def omit_program(report, contents):
                    p = path.parent / 'fixtures/job/report.json';fixture = json.loads(contents[p]);fixture['files'] = {}
                    contents[p] = json.dumps(fixture).encode();report['fixtures']['job']['assets'] = {}
                    report['fixtures']['job']['report_sha256'] = hashlib.sha256(contents[p]).hexdigest()
                trial(omit_program)
            else:
                trial(lambda r, f: rewrite_source(r, f, tb, 'kws_fe_axil_stream_top', 'kws_fe_axil_top'))
                trial(lambda r, f: rewrite_source(r, f, 'rtl/v1/frontend/kws_fe_axi_stream_top.sv',
                                                  ".STREAM_PCM(1'b1)", ".STREAM_PCM(1'b0)"))
                for role in ('abi2_axil_adapter', 'kws_fe_csr', 'kws_fe_axi_stream_top'):
                    trial(lambda r, f, role=role: rewrite_source(r, f, 'rtl/v1/frontend/kws_fe_axil_stream_top.sv', role, 'mock_role'))
            for index, old, new in [(5, 'seed=1', 'seed=7'), (6, '"SEED=7"', '"SEED=1"'),
                                   (7, '"BAD_EXPECT=1"', '"WRONG=1"'), (7, 'Fatal: ', 'Fatal: wrong '),
                                   (7, 'case=3' if suite == 'local_stream_fault' else 'address=900',
                                        'case=4' if suite == 'local_stream_fault' else 'address=904')]:
                def mutate_log(report, contents, index=index, old=old, new=new):
                    stage = report['stages'][index];p = Path(stage['log'])
                    contents[p] = contents[p].replace(old.encode(), new.encode())
                    self.assertNotEqual(contents[p], files[p]);stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
                trial(mutate_log)

    def test_stream_extensions_preserve_explicit_26_suite_historical_policy(self):
        policy = {suite: caps for suite, caps in PRE_ABORT_POLICY.items() if suite in LOCAL_STREAM_26}
        negatives = {key: target for key, target in PRE_ABORT_NEGATIVES.items() if key[0] in LOCAL_STREAM_26}
        self.assertEqual(len(policy), 26);self.assertEqual(len(negatives), 18)
        source = ('CAPABILITY_POLICY = ' + repr(policy) + '\ncases = '
                  + repr([(suite, injection, target) for (suite, injection), target in negatives.items()]) + '\n').encode()
        self.assertEqual(frozen_capability_policy(source.decode()), policy)
        self.assertEqual(frozen_negative_cases(source.decode()), negatives)
        record = dict(passed=True, source_sha256={'rtl/v1/frontend/mock.sv': 'rtl',
            'scripts/run_kws_fe_regression.py': hashlib.sha256(source).hexdigest()},
            runs=[('memory', 1), ('memory', 7)], negatives=[],
            verified_capabilities=[dict(suite='memory', seed=seed, capabilities=[], invocation_count=1) for seed in (1, 7)])
        with self.assertRaisesRegex(ValueError, 'current capability policy'):
            bind_closure_policy([record], source)
        bound_negatives, bound_policy, _ = bind_closure_policy([record], source, historical=True)
        result = merge_records([record], ['memory'], [1, 7], bound_negatives, bound_policy, historical=True)
        self.assertEqual(result['closure_scope'], 'historical')
        self.assertFalse(result['full_current_validation_matrix'])

    @staticmethod
    def local_stream_log(seed=1):
        cover = (f'FE_LOCAL_STREAM_COVER seed={seed} local_stalls=2 full_stalls=3 pcm_busy=4 '
                 'future_stalls=5 future_targets=3 begin_stalls=6 producer_delays=7 last_ack_holds=4')
        return '\n'.join([*LOCAL_STREAM_JOBS, LOCAL_STREAM_CANCEL, cover, LOCAL_STREAM_TOTAL, LOCAL_STREAM_PASS])

    @classmethod
    def local_stream_fixture(cls):
        """In-memory compiler/fixture/log evidence; no HDL execution is implied."""
        path, report, files = cls.pcm_ring_fixture()
        root, snapshot = path.parent, Path(report['snapshot'])

        def put(p, text):
            files[p] = text.encode()
            return hashlib.sha256(files[p]).hexdigest()

        sources = report['source_sha256']
        sources.pop('tb/v1/frontend/kws_fe_pcm_ring_tb.sv')
        local = 'rtl/v1/frontend/kws_fe_local_top.sv'
        sources[local] = put(snapshot / local,
            'module kws_fe_local_top #(parameter bit STREAM_PCM=0); kws_fe_pcm_ring samples(); endmodule')
        tb = 'tb/v1/frontend/kws_fe_local_stream_tb.sv'
        sources[tb] = put(snapshot / tb,
            "module kws_fe_local_stream_tb; kws_fe_local_top #(.STREAM_PCM(1'b1)) dut(); endmodule\n// "
            + cls.local_stream_log() + '\n// ' + LOCAL_STREAM_NEGATIVE)
        runner = 'scripts/run_kws_fe_regression.py'
        sources[runner] = put(snapshot / runner,
            'COMPILE_SOURCE_FORMAT = ' + repr(COMPILE_SOURCE_FORMAT) + '\n# --workspace-abort-mode\n'
            + 'CAPABILITY_POLICY = ' + repr(CAPABILITY_POLICY) + '\ncases = '
            + repr([('local_stream', 'BAD_EXPECT', LOCAL_STREAM_NEGATIVE)]) + '\n')
        assets = {name: '0000\n' for name in ('program.mem', 'pcm.mem', 'job_power.mem', 'job_mel.mem', 'job_features.mem')}
        assets['job_counts.mem'] = '0000000c\n00000065\n00000fc8\n'
        hashes = {name: put(root / 'fixtures/job' / name, data) for name, data in assets.items()}
        fixture_hash = put(root / 'fixtures/job/report.json', json.dumps(dict(passed=True,
            checkpoint_sha256=CHECKPOINT, files=hashes, sources={}, waves=12, frames_per_job=101,
            feature_bytes_per_job=4040)))
        report.update(fixtures={'job': dict(report_sha256=fixture_hash, assets=hashes)},
            suites=['local_stream'], stages=report['stages'][:3], runs=[], negatives=[], negative_invocations=1)

        def stage(name, command, log, directory=root):
            logfile = directory / (name + '.log')
            report['stages'].append(dict(stage=name, command=command, cwd=str(directory), log=str(logfile),
                sha256=put(logfile, log), timeout=False, exit_code=0))

        hdl = [snapshot / name for name in sources if name.endswith('.sv')]
        response = root / 'compile_sources.f'
        report['compile_response'] = dict(format=COMPILE_SOURCE_FORMAT, path=str(response),
            sha256=put(response, compile_response_text(hdl, snapshot)), sources=[p.as_posix() for p in hdl])
        stage('compile', ['xvlog.bat', '--sv', '--include', str(snapshot), '--file', str(response)],
              '\n'.join(f'Analyzing SystemVerilog file "{p}"' for p in hdl))
        elab = ['kws_fe_local_stream_tb', '--snapshot', 'local_stream', '--timescale', '1ns/1ps', '--mt', 'off']
        stage('elab_local_stream', ['xelab.bat', *elab], 'Running: /tools/xelab.exe ' + ' '.join(elab)
              + '\nBuilt simulation snapshot local_stream\n')
        for seed, injection in ((1, None), (7, None), (1, 'BAD_EXPECT')):
            values = simulation_plusargs('local_stream', seed, injection=injection)
            command = ['xsim.bat', 'local_stream', '--R', '--onerror', 'quit', '--onfinish', 'quit',
                       '--nosignalhandlers', '--sv_seed', str(seed)]
            for value in values:
                command += ['--testplusarg', f'"{value}"']
            startup = '# xsim {local_stream}' + ''.join(f' -testplusarg "{value}"' for value in values)
            startup += f' -autoloadwcfg -runall -onfinish quit -onerror quit -nosignalhandlers -sv_seed {seed}\n'
            if injection:
                directory = root / 'negative_local_stream_bad_expect'
                stage('negative', command, startup + 'Fatal: ' + LOCAL_STREAM_NEGATIVE + '\n', directory)
                report['negatives'].append(dict(suite='local_stream', injection=injection, expected=LOCAL_STREAM_NEGATIVE,
                    case_id=None, bridge=False, passed=True, directory=str(directory)))
            else:
                directory = root / f'local_stream_{seed}'
                stage('run', command, startup + cls.local_stream_log(seed) + '\n', directory)
                report['runs'].append(dict(suite='local_stream', seed=seed, case_id=None, bridge=False,
                    passed=True, marker=LOCAL_STREAM_PASS, log=str(directory / 'run.log')))
            for name, data in assets.items():
                put(directory / name, data)
        return path, report, files

    def test_local_stream_each_marker_field_and_details(self):
        valid = self.local_stream_log()
        self.assertEqual(check_positive('local_stream', valid, {}, expected_seed=1), LOCAL_STREAM_PASS)
        self.assertEqual(check_positive('local_stream', self.local_stream_log(7), {}, expected_seed=7), LOCAL_STREAM_PASS)
        for line in (LOCAL_STREAM_PASS, LOCAL_STREAM_TOTAL, LOCAL_STREAM_CANCEL, *LOCAL_STREAM_JOBS):
            for field in line.split()[1:]:
                key, value = field.split('=')
                broken_line = line.replace(field, key + '=' + str(int(value) + 1), 1)
                with self.subTest(line=line.split()[0], field=field), self.assertRaises(ValueError):
                    check_positive('local_stream', valid.replace(line, broken_line, 1), {}, expected_seed=1)
            for broken in (valid.replace(line, '', 1), valid + '\n' + line):
                with self.subTest(detail=line), self.assertRaises(ValueError):
                    check_positive('local_stream', broken, {}, expected_seed=1)
        cover = next(line for line in valid.splitlines() if line.startswith('FE_LOCAL_STREAM_COVER '))
        mutations = [LOCAL_STREAM_PASS, valid.replace(cover, ''), valid + '\n' + cover,
            valid.replace(LOCAL_STREAM_JOBS[0], LOCAL_STREAM_JOBS[1]),
            valid.replace('\n'.join(LOCAL_STREAM_JOBS), '\n'.join(reversed(LOCAL_STREAM_JOBS))),
            valid + '\nOTHER_PASS count=1', valid + '\nWARNING: hidden', valid + '\nError: hidden']
        for field in cover.split()[1:]:
            key, value = field.split('=')
            changed = '7' if key == 'seed' else '0'
            mutations.append(valid.replace(cover, cover.replace(field, key + '=' + changed)))
            mutations.append(valid.replace(cover, cover.replace(field, key + '=-1')))
        for label in ('JOB', 'TOTAL', 'CANCEL', 'COVER'):
            mutations.extend([valid + '\nFE_LOCAL_STREAM_' + label + ' ',
                              valid + '\nFE_LOCAL_STREAM_' + label + ' malformed'])
        for broken in mutations:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('local_stream', broken, {}, expected_seed=1)
        for missing in (None, True, '1'):
            with self.subTest(seed=missing), self.assertRaisesRegex(ValueError, 'invocation seed required'):
                check_positive('local_stream', valid, {}, expected_seed=missing)

    def test_local_stream_negative_precise_pollution_target(self):
        expected = LOCAL_STREAM_NEGATIVE
        valid = 'Fatal: ' + expected + '\nTime: 100 ns\n'
        check_negative(valid, expected)
        for broken in [valid.replace('wave=8', 'wave=9'), valid.replace('frame=0', 'frame=1'),
                valid.replace('byte=0', 'byte=1'), valid.replace('BAD_EXPECT', 'EARLY_OVERWRITE'),
                valid.replace('Fatal: ', 'Fatal: unrelated '), valid.replace(expected, expected + ' extra'),
                'Fatal: STREAM feature oracle mismatch', 'Fatal: stream checker-negative corruption escaped detection',
                'INFO: ' + expected + '\nFatal: arbitrary', valid + valid, valid + '\n' + LOCAL_STREAM_PASS,
                valid + '\nOTHER_PASS count=1', valid + '\nWARNING: hidden', valid + '\nERROR: hidden']:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_negative(broken, expected)

    def test_local_stream_audit_capability_and_current_matrix(self):
        path, report, files = self.local_stream_fixture()
        record = self.audit_memory(path, report, files)
        self.assertEqual(record['runs'], [('local_stream', 1), ('local_stream', 7)])
        self.assertEqual(record['positive_invocations'], 2)
        self.assertEqual(record['negative_invocations'], 1)
        self.assertEqual(record['verified_capabilities'], [dict(suite='local_stream', seed=seed,
            capabilities=['local_stream_pcm_v1'], invocation_count=1) for seed in (1, 7)])
        self.assertEqual(len(LOCAL_STREAM_26), 26)
        plan = planned_invocations(sorted(LOCAL_STREAM_26), [1, 7], 'batched')
        self.assertEqual(len(plan), 64)
        self.assertEqual(len({(run['suite'], run['seed']) for run in plan}), 52)
        self.assertEqual(len([key for key in PRE_ABORT_NEGATIVES if key[0] in LOCAL_STREAM_26]), 18)
        runner = files[Path(report['snapshot']) / 'scripts/run_kws_fe_regression.py']
        negatives, policy, _ = bind_closure_policy([record], runner)
        result = merge_records([record], ['local_stream'], [1, 7], negatives, policy)
        self.assertFalse(result['full_current_validation_matrix'])
        for missing in ([], record['verified_capabilities'][:1],
                [dict(suite='local_stream', seed=seed, capabilities=[], invocation_count=1) for seed in (1, 7)]):
            with self.subTest(capabilities=missing), self.assertRaisesRegex(ValueError, 'missing verified capabilities'):
                merge_records([dict(record, verified_capabilities=missing)], ['local_stream'], [1, 7], negatives, policy)

    def test_local_stream_audit_identity_fixture_and_policy_mutations(self):
        path, baseline, files = self.local_stream_fixture()
        snapshot = Path(baseline['snapshot'])
        mutations = []
        def changed(label, edit):
            report, contents = copy.deepcopy(baseline), dict(files)
            edit(report, contents)
            mutations.append((label, report, contents))
        def rewrite_source(report, contents, name, old, new):
            p = snapshot / name
            contents[p] = contents[p].replace(old.encode(), new.encode())
            self.assertNotEqual(contents[p], files[p])
            report['source_sha256'][name] = hashlib.sha256(contents[p]).hexdigest()
        def remove_negative(report, contents):
            report['negatives'] = [];report['stages'].pop();report['negative_invocations'] = 0
        changed('missing required negative', remove_negative)
        changed('seed7 reuses seed1 log', lambda r, f: r['runs'][1].update(log=r['runs'][0]['log']))
        for name in ('kws_fe_local_top.sv', 'kws_fe_pcm_ring.sv', 'kws_fe_hamming_table.svh'):
            changed('missing ' + name, lambda r, f, name=name: r['source_sha256'].pop(('rtl/kws/frontend/' if name == 'kws_fe_hamming_table.svh' else 'rtl/v1/frontend/') + name))
        changed('missing stream TB manifest', lambda r, f:
                r['source_sha256'].pop('tb/v1/frontend/kws_fe_local_stream_tb.sv'))
        def renamed_local_source(report, contents):
            old_name = 'rtl/v1/frontend/kws_fe_local_top.sv'
            new_name = 'rtl/v1/frontend/unrecognized_stream_top.sv'
            old, new = snapshot / old_name, snapshot / new_name
            contents[new] = contents.pop(old)
            report['source_sha256'][new_name] = report['source_sha256'].pop(old_name)
            response = path.parent / 'compile_sources.f'
            sources = [new if Path(p) == old else Path(p) for p in report['compile_response']['sources']]
            contents[response] = compile_response_text(sources, snapshot).encode()
            report['compile_response'].update(sources=[p.as_posix() for p in sources],
                sha256=hashlib.sha256(contents[response]).hexdigest())
            stage = report['stages'][3];p = Path(stage['log'])
            contents[p] = contents[p].replace(str(old).encode(), str(new).encode())
            stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
        changed('self-consistent wrong frozen local RTL identity', renamed_local_source)
        for worker in ('fixtures/job', 'local_stream_7', 'negative_local_stream_bad_expect'):
            changed('changed fixture ' + worker, lambda r, f, worker=worker:
                    f.update({path.parent / worker / 'pcm.mem': b'ffff\n'}))
        for name in ('program.mem', 'pcm.mem', 'job_counts.mem', 'job_power.mem', 'job_mel.mem', 'job_features.mem'):
            def missing_asset(report, contents, name=name):
                p = path.parent / 'fixtures/job/report.json'
                oracle = json.loads(contents[p]);oracle['files'].pop(name)
                contents[p] = json.dumps(oracle).encode()
                report['fixtures']['job']['assets'].pop(name)
                report['fixtures']['job']['report_sha256'] = hashlib.sha256(contents[p]).hexdigest()
            changed('self-consistent missing ' + name, missing_asset)
        for key in ('waves', 'frames_per_job', 'feature_bytes_per_job'):
            def wrong_profile(report, contents, key=key):
                p = path.parent / 'fixtures/job/report.json'
                oracle = json.loads(contents[p]);oracle[key] += 1
                contents[p] = json.dumps(oracle).encode()
                report['fixtures']['job']['report_sha256'] = hashlib.sha256(contents[p]).hexdigest()
            changed('wrong profile ' + key, wrong_profile)
        tb = 'tb/v1/frontend/kws_fe_local_stream_tb.sv'
        for old in ('FE_LOCAL_STREAM_PASS ', 'FE_LOCAL_STREAM_TOTAL ', 'FE_LOCAL_STREAM_CANCEL ',
                'FE_LOCAL_STREAM_JOB ', 'FE_LOCAL_STREAM_COVER ', LOCAL_STREAM_NEGATIVE):
            changed('missing source marker ' + old, lambda r, f, old=old: rewrite_source(r, f, tb, old, 'REMOVED '))
        changed('preload mode masquerades as stream', lambda r, f: rewrite_source(r, f, tb, ".STREAM_PCM(1'b1)", ".STREAM_PCM(1'b0)"))
        changed('local top lost ring implementation', lambda r, f: rewrite_source(r, f,
            'rtl/v1/frontend/kws_fe_local_top.sv', 'kws_fe_pcm_ring', 'legacy_samples'))
        runner = 'scripts/run_kws_fe_regression.py'
        for old, new in [("'local_stream': ['local_stream_pcm_v1'], ", ''),
                         ("'local_stream': ['local_stream_pcm_v1']", "'local_stream': []"),
                         ('CAPABILITY_POLICY', 'OLD_POLICY'), ('local_stream_pcm_v1', 'local_stream_pcm_v0')]:
            changed('frozen policy ' + new, lambda r, f, old=old, new=new: rewrite_source(r, f, runner, old, new))
        for label, report, contents in mutations:
            with self.subTest(mutation=label), self.assertRaises(ValueError):
                self.audit_memory(path, report, contents)
        for index, old, new in [(5, 'wave=8', 'wave=9'), (5, 'FE_LOCAL_STREAM_COVER seed=1', 'FE_LOCAL_STREAM_COVER seed=7'),
                (6, '"SEED=7"', '"SEED=1"'), (6, '-sv_seed 7', '-sv_seed 1'),
                (7, '"BAD_EXPECT=1"', '"WRONG=1"'), (7, 'byte=0', 'byte=1'), (7, 'frame=0', 'frame=1')]:
            report, contents = copy.deepcopy(baseline), dict(files)
            stage = report['stages'][index];p = Path(stage['log'])
            contents[p] = contents[p].replace(old.encode(), new.encode())
            self.assertNotEqual(contents[p], files[p])
            stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
            with self.subTest(log_mutation=old), self.assertRaises(ValueError):
                self.audit_memory(path, report, contents)

    def test_local_stream_extension_preserves_25_suite_historical_policy(self):
        # Previous runner 4dcc22e8... is a 25-suite/17-negative historical
        # policy, not a silently upgraded 26-suite closure.
        old_policy = {s: c for s, c in PRE_ABORT_POLICY.items() if s in RING_25}
        old_negatives = {k: v for k, v in PRE_ABORT_NEGATIVES.items() if k[0] in RING_25}
        self.assertEqual(len(old_policy), 25)
        self.assertEqual(len(old_negatives), 17)
        source = ('CAPABILITY_POLICY = ' + repr(old_policy) + '\ncases = '
                  + repr([(s, i, e) for (s, i), e in old_negatives.items()]) + '\n').encode()
        self.assertEqual(frozen_capability_policy(source.decode()), old_policy)
        self.assertEqual(frozen_negative_cases(source.decode()), old_negatives)
        record = dict(passed=True, source_sha256={'rtl/v1/frontend/mock.sv': 'rtl',
            'scripts/run_kws_fe_regression.py': hashlib.sha256(source).hexdigest()},
            runs=[('memory', 1), ('memory', 7)], negatives=[],
            verified_capabilities=[dict(suite='memory', seed=seed, capabilities=[], invocation_count=1) for seed in (1, 7)])
        with self.assertRaisesRegex(ValueError, 'current capability policy'):
            bind_closure_policy([record], source)
        negatives, policy, _ = bind_closure_policy([record], source, historical=True)
        result = merge_records([record], ['memory'], [1, 7], negatives, policy, historical=True)
        self.assertEqual(result['closure_scope'], 'historical')
        self.assertFalse(result['full_current_validation_matrix'])

    @staticmethod
    def pcm_ring_log(seed=1):
        cover = (f'FE_PCM_RING_COVER seed={seed} random_holds=2 random_hold_cycles=3 '
                 'release_no_bypass=1 release_loaded_no_bypass=1 scope=standalone_storage_service')
        return '\n'.join([*PCM_RING_PROFILES, cover, PCM_RING_PASS])

    @classmethod
    def pcm_ring_fixture(cls):
        """In-memory report exercises real response/include/asset/identity gates."""
        root = Path('audit-ring-memory-fixture').resolve()
        snapshot, files = root / 'snapshot', {}

        def put(path, text):
            files[Path(path)] = text.encode()
            return hashlib.sha256(files[Path(path)]).hexdigest()

        runner_text = ('COMPILE_SOURCE_FORMAT = ' + repr(COMPILE_SOURCE_FORMAT)
                       + '\n# --workspace-abort-mode\nCAPABILITY_POLICY = ' + repr(CAPABILITY_POLICY)
                       + '\ncases = ' + repr([('pcm_ring', injection, expected)
                                              for injection, expected in PCM_RING_NEGATIVES.items()]) + '\n')
        sources = {
            'rtl/v1/frontend/kws_fe_pcm_ring.sv': put(snapshot / 'rtl/v1/frontend/kws_fe_pcm_ring.sv',
                '`include "rtl/kws/frontend/kws_fe_hamming_table.svh"\nmodule kws_fe_pcm_ring; endmodule'),
            'rtl/kws/frontend/kws_fe_hamming_table.svh': put(snapshot / 'rtl/kws/frontend/kws_fe_hamming_table.svh',
                '// Frozen Hamming values.'),
            'tb/v1/frontend/kws_fe_pcm_ring_tb.sv': put(snapshot / 'tb/v1/frontend/kws_fe_pcm_ring_tb.sv',
                'module kws_fe_pcm_ring_tb; endmodule\n// ' + cls.pcm_ring_log()
                + '\n// ' + '\n// '.join(PCM_RING_NEGATIVES.values())),
            'scripts/run_kws_fe_regression.py': put(snapshot / 'scripts/run_kws_fe_regression.py', runner_text),
        }
        hamming = '0000\n'
        asset_hash = put(root / 'fixtures/base/hamming.mem', hamming)
        fixture_hash = put(root / 'fixtures/base/report.json', json.dumps(dict(passed=True,
            checkpoint_sha256=CHECKPOINT, files={'hamming.mem': asset_hash}, sources={})))
        report = dict(passed=True, checkpoint_sha256=CHECKPOINT, snapshot=str(snapshot), source_sha256=sources,
            fixtures={'base': dict(report_sha256=fixture_hash, assets={'hamming.mem': asset_hash})},
            suites=['pcm_ring'], seeds=[1, 7], stages=[], runs=[], negatives=[], negative_requested=True,
            workspace_abort_mode='batched', planned_positive_invocations=2, positive_invocations=2,
            negative_invocations=2, workspace_abort_positive_invocations=0, workspace_abort_positive_initial_resets=0,
            workspace_abort_negative_invocations=0, workspace_abort_negative_initial_resets=0)

        def stage(name, command, log, directory=root):
            logfile = directory / (name + '.log')
            report['stages'].append(dict(stage=name, command=command, cwd=str(directory), log=str(logfile),
                sha256=put(logfile, log), timeout=False, exit_code=0))

        for tool in ('xvlog', 'xelab', 'xsim'):
            stage('version_' + tool, [tool + '.bat', '--version'], 'v2021.1')
        hdl = [snapshot / name for name in sources if name.endswith('.sv')]
        response = root / 'compile_sources.f'
        response_hash = put(response, compile_response_text(hdl, snapshot))
        report['compile_response'] = dict(format=COMPILE_SOURCE_FORMAT, path=str(response), sha256=response_hash,
                                          sources=[p.as_posix() for p in hdl])
        stage('compile', ['xvlog.bat', '--sv', '--include', str(snapshot), '--file', str(response)],
              '\n'.join(f'Analyzing SystemVerilog file "{p}"' for p in hdl))
        elab = ['kws_fe_pcm_ring_tb', '--snapshot', 'pcm_ring', '--timescale', '1ns/1ps', '--mt', 'off']
        stage('elab_pcm_ring', ['xelab.bat', *elab], 'Running: /tools/xelab.exe ' + ' '.join(elab)
              + '\nBuilt simulation snapshot pcm_ring\n')
        for seed, injection in [(1, None), (7, None), (1, 'BAD_EXPECT'), (1, 'EARLY_OVERWRITE')]:
            values = simulation_plusargs('pcm_ring', seed, injection=injection)
            command = ['xsim.bat', 'pcm_ring', '--R', '--onerror', 'quit', '--onfinish', 'quit',
                       '--nosignalhandlers', '--sv_seed', str(seed)]
            for value in values:
                command += ['--testplusarg', f'"{value}"']
            startup = '# xsim {pcm_ring}' + ''.join(f' -testplusarg "{value}"' for value in values)
            startup += f' -autoloadwcfg -runall -onfinish quit -onerror quit -nosignalhandlers -sv_seed {seed}\n'
            if injection:
                directory = root / ('negative_pcm_ring_' + injection.lower())
                expected = PCM_RING_NEGATIVES[injection]
                stage('negative', command, startup + 'Fatal: ' + expected + '\n', directory)
                report['negatives'].append(dict(suite='pcm_ring', injection=injection, expected=expected,
                    case_id=None, bridge=False, passed=True, directory=str(directory)))
            else:
                directory = root / f'pcm_ring_{seed}'
                stage('run', command, startup + cls.pcm_ring_log(seed) + '\n', directory)
                report['runs'].append(dict(suite='pcm_ring', seed=seed, case_id=None, bridge=False,
                    passed=True, marker=PCM_RING_PASS, log=str(directory / 'run.log')))
            put(directory / 'hamming.mem', hamming)
        return root / 'report.json', report, files

    def test_pcm_ring_exact_counts_profiles_and_cover(self):
        valid = self.pcm_ring_log()
        self.assertEqual(check_positive('pcm_ring', valid, {}, expected_seed=1), PCM_RING_PASS)
        self.assertEqual(check_positive('pcm_ring', self.pcm_ring_log(7), {}, expected_seed=7), PCM_RING_PASS)
        for field in PCM_RING_PASS.split()[1:-1]:
            key, value = field.split('=')
            broken = valid.replace(field, key + '=' + str(int(value) + 1))
            with self.subTest(changed_count=field), self.assertRaises(ValueError):
                check_positive('pcm_ring', broken, {}, expected_seed=1)
        cover = valid.splitlines()[2]
        mutations = [PCM_RING_PASS, valid.replace(PCM_RING_PROFILES[0], ''),
            valid.replace(PCM_RING_PROFILES[1], PCM_RING_PROFILES[0]),
            '\n'.join([*reversed(PCM_RING_PROFILES), cover, PCM_RING_PASS]),
            valid + '\n' + PCM_RING_PROFILES[0], valid + '\nFE_PCM_RING_PROFILE ',
            valid.replace('frame_reads=48480', 'frame_reads=48481'), valid.replace('epoch=4567', 'epoch=4568'),
            valid.replace(cover, ''), valid + '\n' + cover, valid + '\nFE_PCM_RING_COVER malformed',
            valid.replace('seed=1', 'seed=7'), valid.replace('random_holds=2', 'random_holds=0'),
            valid.replace('random_holds=2', 'random_holds=96961'),
            valid.replace('random_hold_cycles=3', 'random_hold_cycles=1'),
            valid.replace('random_hold_cycles=3', 'random_hold_cycles=7'),
            valid.replace('release_no_bypass=1', 'release_no_bypass=0'),
            valid.replace('release_loaded_no_bypass=1', 'release_loaded_no_bypass=0'),
            valid.replace('standalone_storage_service', 'complete_streaming_fe'),
            valid.replace('cycles=700000', 'cycles=2000001'), valid.replace('cycles=700000', 'cycles=0'),
            valid + '\n' + PCM_RING_PASS, valid + '\nOTHER_PASS count=1', valid + '\nWARNING: hidden']
        for broken in mutations:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('pcm_ring', broken, {}, expected_seed=1)
        with self.assertRaisesRegex(ValueError, 'invocation seed required'):
            check_positive('pcm_ring', valid, {})

    def test_pcm_ring_negative_exact_target(self):
        for injection, expected in PCM_RING_NEGATIVES.items():
            good = 'Fatal: ' + expected + '\nTime: 100 ns\n'
            check_negative(good, expected)
            other = next(value for key, value in PCM_RING_NEGATIVES.items() if key != injection)
            mutations = ['Fatal: ' + other, good.replace('tag=4567', 'tag=4566'),
                good.replace('pcm=', 'wrong_pcm='), good.replace('expected=', 'wrong_expected='),
                good.replace('Fatal: ', 'Fatal: unrelated '), good.replace(expected, expected + ' unrelated'),
                'Fatal: ring response mismatch', 'Fatal: checker-negative mutation was not detected',
                'INFO: ' + expected + '\nFatal: unrelated', good + good,
                good + '\n' + PCM_RING_PASS, good + '\nWARNING: hidden']
            for broken in mutations:
                with self.subTest(injection=injection, log=broken), self.assertRaises(ValueError):
                    check_negative(broken, expected)

    def test_pcm_ring_audit_and_capability(self):
        path, report, files = self.pcm_ring_fixture()
        record = self.audit_memory(path, report, files)
        self.assertEqual(len(report['stages']), 9)
        self.assertEqual(record['runs'], [('pcm_ring', 1), ('pcm_ring', 7)])
        self.assertEqual(record['positive_invocations'], 2)
        self.assertEqual(record['negative_invocations'], 2)
        # Preserve the PCM-ring-era 25-suite acceptance target explicitly.
        ring_era_suites = sorted(RING_25)
        self.assertEqual(len(ring_era_suites), 25)
        full_plan = planned_invocations(ring_era_suites, [1, 7], 'batched')
        self.assertEqual(len(full_plan), 62)
        self.assertEqual(len({(run['suite'], run['seed']) for run in full_plan}), 50)
        self.assertEqual(len([key for key in PRE_ABORT_NEGATIVES if key[0] in RING_25]), 17)
        self.assertEqual(record['verified_capabilities'], [dict(suite='pcm_ring', seed=seed,
            capabilities=['pcm_ring_storage_v1'], invocation_count=1) for seed in (1, 7)])
        runner_bytes = files[Path(report['snapshot']) / 'scripts/run_kws_fe_regression.py']
        negatives, policy, _ = bind_closure_policy([record], runner_bytes)
        closed = merge_records([record], ['pcm_ring'], [1, 7], negatives, policy)
        self.assertEqual(closed['physical_positive_invocations'], 2)
        self.assertFalse(closed['full_current_validation_matrix'])
        for missing in [[], [dict(suite='pcm_ring', seed=seed, capabilities=[], invocation_count=1)
                             for seed in (1, 7)], record['verified_capabilities'][:1]]:
            with self.assertRaisesRegex(ValueError, 'missing verified capabilities'):
                merge_records([dict(record, verified_capabilities=missing)], ['pcm_ring'], [1, 7], negatives, policy)

    def test_pcm_ring_audit_identity_and_fixture_mutations(self):
        path, baseline, files = self.pcm_ring_fixture()
        snapshot = Path(baseline['snapshot'])
        mutations = []
        def changed(label, edit):
            report, contents = copy.deepcopy(baseline), dict(files)
            edit(report, contents)
            mutations.append((label, report, contents))
        def remove_negative(report, contents):
            report['negatives'].pop()
            report['stages'].pop()
            report['negative_invocations'] = 1
        changed('missing second negative', remove_negative)
        changed('seed7 reuses seed1 log', lambda r, f: r['runs'][1].update(log=r['runs'][0]['log']))
        changed('missing ring RTL manifest', lambda r, f: r['source_sha256'].pop('rtl/v1/frontend/kws_fe_pcm_ring.sv'))
        changed('missing Hamming header manifest', lambda r, f: r['source_sha256'].pop('rtl/kws/frontend/kws_fe_hamming_table.svh'))
        changed('changed frozen fixture', lambda r, f: f.update({path.parent / 'fixtures/base/hamming.mem': b'ffff\n'}))
        changed('changed positive worker fixture', lambda r, f: f.update({path.parent / 'pcm_ring_7/hamming.mem': b'ffff\n'}))
        changed('changed negative worker fixture', lambda r, f: f.update({path.parent / 'negative_pcm_ring_bad_expect/hamming.mem': b'ffff\n'}))
        changed('negative wrong injection', lambda r, f: r['stages'][-1]['command'].__setitem__(-1, '"BAD_EXPECT=1"'))
        def missing_hamming(report, contents):
            oracle = dict(passed=True, checkpoint_sha256=CHECKPOINT, files={}, sources={})
            p = path.parent / 'fixtures/base/report.json'
            contents[p] = json.dumps(oracle).encode()
            report['fixtures']['base'] = dict(report_sha256=hashlib.sha256(contents[p]).hexdigest(), assets={})
        changed('self-consistent missing Hamming asset', missing_hamming)
        def missing_source_contract(report, contents):
            name = 'tb/v1/frontend/kws_fe_pcm_ring_tb.sv'
            contents[snapshot / name] = contents[snapshot / name].replace(b'release_loaded_no_bypass=1', b'release_loaded_no_bypass=0')
            report['source_sha256'][name] = hashlib.sha256(contents[snapshot / name]).hexdigest()
        changed('frozen TB lacks required boundary', missing_source_contract)
        def renamed_ring_source(report, contents):
            old_name, new_name = 'rtl/v1/frontend/kws_fe_pcm_ring.sv', 'rtl/v1/frontend/alternate_ring.sv'
            old, new = snapshot / old_name, snapshot / new_name
            contents[new] = contents.pop(old)
            report['source_sha256'][new_name] = report['source_sha256'].pop(old_name)
            response = path.parent / 'compile_sources.f'
            sources = [new if Path(p) == old else Path(p) for p in report['compile_response']['sources']]
            contents[response] = compile_response_text(sources, snapshot).encode()
            report['compile_response'].update(sources=[p.as_posix() for p in sources],
                                               sha256=hashlib.sha256(contents[response]).hexdigest())
            stage = report['stages'][3]
            logfile = Path(stage['log'])
            contents[logfile] = contents[logfile].replace(str(old).encode(), str(new).encode())
            stage['sha256'] = hashlib.sha256(contents[logfile]).hexdigest()
        changed('self-consistent unrecognized DUT source', renamed_ring_source)
        for label, report, contents in mutations:
            with self.subTest(mutation=label), self.assertRaises(ValueError):
                self.audit_memory(path, report, contents)
        for index, old, new in [(5, 'FE_PCM_RING_PROFILE generation=0', 'FE_PCM_RING_PROFILE generation=2'),
                (5, 'FE_PCM_RING_COVER seed=1', 'FE_PCM_RING_COVER seed=7'),
                (6, '"SEED=7"', '"SEED=1"'), (6, '-sv_seed 7', '-sv_seed 1'),
                (7, '"BAD_EXPECT=1"', '"EARLY_OVERWRITE=1"'),
                (8, 'tag=45670400', 'tag=45670401'), (8, 'pcm=307c', 'pcm=307d')]:
            report, contents = copy.deepcopy(baseline), dict(files)
            stage = report['stages'][index]
            logfile = Path(stage['log'])
            contents[logfile] = contents[logfile].replace(old.encode(), new.encode())
            self.assertNotEqual(contents[logfile], files[logfile])
            stage['sha256'] = hashlib.sha256(contents[logfile]).hexdigest()
            with self.subTest(log_mutation=old), self.assertRaises(ValueError):
                self.audit_memory(path, report, contents)

    def test_pcm_ring_policy_extension_preserves_historical_matrix(self):
        old_policy = {suite: capabilities for suite, capabilities in PRE_ABORT_POLICY.items() if suite in BASELINE_24}
        old_negatives = {key: expected for key, expected in PRE_ABORT_NEGATIVES.items() if key[0] in BASELINE_24}
        old_source = ('CAPABILITY_POLICY = ' + repr(old_policy) + '\ncases = '
                      + repr([(suite, injection, expected) for (suite, injection), expected in old_negatives.items()]) + '\n').encode()
        self.assertEqual(len(old_policy), 24)
        self.assertEqual(len(old_negatives), 15)
        self.assertEqual(frozen_capability_policy(old_source.decode()), old_policy)
        self.assertEqual(frozen_negative_cases(old_source.decode()), old_negatives)
        historical = dict(passed=True, source_sha256={'rtl/v1/frontend/mock.sv': 'rtl',
            'scripts/run_kws_fe_regression.py': hashlib.sha256(old_source).hexdigest()},
            runs=[('memory', 1), ('memory', 7)], negatives=[],
            verified_capabilities=[dict(suite='memory', seed=seed, capabilities=[], invocation_count=1) for seed in (1, 7)])
        with self.assertRaisesRegex(ValueError, 'current capability policy'):
            bind_closure_policy([historical], old_source)
        negatives, policy, _ = bind_closure_policy([historical], old_source, historical=True)
        result = merge_records([historical], ['memory'], [1, 7], negatives, policy, historical=True)
        self.assertEqual(result['closure_scope'], 'historical')
        self.assertFalse(result['full_current_validation_matrix'])

    @classmethod
    def workspace_fixture(cls, mode='batched'):
        path, report, files = cls.audit_fixture()
        root, snapshot = path.parent, Path(report['snapshot'])

        def put(p, text):
            files[p] = text.encode()
            return hashlib.sha256(files[p]).hexdigest()

        old_tb = 'tb/v1/frontend/kws_fe_csr_tb.sv'
        report['source_sha256'].pop(old_tb)
        files.pop(snapshot / old_tb)
        tb = 'tb/v1/frontend/kws_fe_workspace_abort_tb.sv'
        report['source_sha256'][tb] = put(snapshot / tb,
            '`include "tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh"\n'
            '// FE_WORKSPACE_ABORT_SCOPE \nmodule kws_fe_workspace_abort_tb; endmodule')
        runner = 'scripts/run_kws_fe_regression.py'
        report['source_sha256'][runner] = put(snapshot / runner,
            '# --workspace-abort-mode\ncases = [("workspace_abort", "CORRUPT_FEATURE", "FE_WORKSPACE_ABORT oracle mismatch"),'
            '("workspace_abort", "BAD_LIFETIME", "FE_INPLACE lifetime oracle mismatch")]\n')
        fixture_hash = put(root / 'fixtures/job/report.json', json.dumps(
            dict(passed=True, checkpoint_sha256=CHECKPOINT, files={}, sources={})))
        report.update(suites=['workspace_abort'], seeds=[1, 7], runs=[], negatives=[], workspace_abort_mode=mode,
                      fixtures={'job': dict(report_sha256=fixture_hash, assets={})})
        report['stages'] = report['stages'][:3]

        def stage(name, command, log, directory=root):
            logfile = directory / (name + '.log')
            report['stages'].append(dict(stage=name, command=command, cwd=str(directory), log=str(logfile),
                                         sha256=put(logfile, log), exit_code=0, timeout=False))

        hdl = [str(snapshot / p) for p in report['source_sha256'] if p.endswith('.sv')]
        stage('compile', ['xvlog.bat', '--sv', '--include', str(snapshot), *hdl],
              '\n'.join(f'Analyzing SystemVerilog file "{p}"' for p in hdl))
        elab = ['kws_fe_workspace_abort_tb', '--snapshot', 'workspace_abort', '--timescale', '1ns/1ps', '--mt', 'off']
        stage('elab_workspace_abort', ['xelab.bat', *elab],
              'Running: /tools/xelab.exe ' + ' '.join(elab) + '\nBuilt simulation snapshot workspace_abort\n')

        def invocation(seed, case_id, bridge, injection=None):
            command = ['xsim.bat', 'workspace_abort', '--R', '--onerror', 'quit', '--onfinish', 'quit',
                       '--nosignalhandlers', '--sv_seed', str(seed)]
            plusargs = simulation_plusargs('workspace_abort', seed, case_id, bridge, injection)
            for value in plusargs:
                command += ['--testplusarg', f'"{value}"']
            startup = '# xsim {workspace_abort}' + ''.join(f' -testplusarg "{value}"' for value in plusargs)
            startup += f' -autoloadwcfg -runall -onfinish quit -onerror quit -nosignalhandlers -sv_seed {seed}\n'
            return command, startup

        plan = planned_invocations(report['suites'], report['seeds'], mode)
        for item in plan:
            command, startup = invocation(item['seed'], item['case_id'], item['bridge'])
            lines, details = workspace_abort_expectations(item['case_id'], item['bridge'])
            log = '\n'.join([startup, lines['SCOPE'], *details, lines['LIFETIME'], lines['TRAFFIC'], lines['MUL'], lines['PASS']])
            directory = root / invocation_directory(**item)
            stage('run', command, log, directory)
            report['runs'].append(dict(**item, log=str(directory / 'run.log'), marker=lines['PASS'], passed=True))
        for injection, expected in [('CORRUPT_FEATURE', 'FE_WORKSPACE_ABORT oracle mismatch'),
                                     ('BAD_LIFETIME', 'FE_INPLACE lifetime oracle mismatch')]:
            command, startup = invocation(1, 1, False, injection)
            directory = root / ('negative_workspace_abort_' + injection.lower() + '_case_1')
            stage('negative', command, startup + workspace_abort_expectations(1)[0]['SCOPE']
                  + '\nFatal: ' + expected + '\n', directory)
            report['negatives'].append(dict(suite='workspace_abort', injection=injection, expected=expected,
                case_id=1, bridge=False, directory=str(directory), passed=True))
        report.update(planned_positive_invocations=len(plan), positive_invocations=len(plan), negative_invocations=2,
                      workspace_abort_positive_invocations=len(plan), workspace_abort_positive_initial_resets=len(plan),
                      workspace_abort_negative_invocations=2, workspace_abort_negative_initial_resets=2)
        return path, report, files

    def test_workspace_case_bridge_counts(self):
        # Independently frozen scalar totals, not another call to the helper
        # under test, protect each selector's arithmetic and the bridge sum.
        scalars = {1: (1096356, 1134837, 505), 2: (1096870, 1135320, 506),
                   3: (1106085, 1144534, 507), 4: (1107091, 1146032, 508),
                   5: (1107132, 1146033, 509), 6: (1096869, 1135320, 506)}
        for case, (requests, muls, retired) in scalars.items():
            lines, details = workspace_abort_expectations(case)
            self.assertIn(f'local_requests={requests} local_responses={requests}', lines['PASS'])
            self.assertIn(f'accepted={muls} responses={muls}', lines['MUL'])
            self.assertIn(f'retired={retired} reset=0 flush=0', lines['TRAFFIC'])
            log = '\n'.join([*lines.values(), *details])
            self.assertEqual(check_positive('workspace_abort', log, {}, workspace_case=case,
                require_inplace_lifetime=True, require_workspace_scope=True), lines['PASS'])
            for broken in [log.replace(lines['LIFETIME'], ''), log.replace('initial_resets=1', 'initial_resets=0'),
                           log.replace(f'case_ids={case}', 'case_ids=1,2,3,4,5,6'), log + '\n' + details[0]]:
                with self.subTest(case=case, broken=broken), self.assertRaises(ValueError):
                    check_positive('workspace_abort', broken, {}, workspace_case=case,
                        require_inplace_lifetime=True, require_workspace_scope=True)
        lines, details = workspace_abort_expectations(bridge=True)
        self.assertIn('local_requests=2202954 local_responses=2202954', lines['PASS'])
        self.assertIn('accepted=2279854 responses=2279854', lines['MUL'])
        self.assertIn('retired=1013 reset=0 flush=0', lines['TRAFFIC'])
        log = '\n'.join([*lines.values(), *details])
        self.assertEqual(check_positive('workspace_abort', log, {}, workspace_bridge=True,
            require_inplace_lifetime=True, require_workspace_scope=True), lines['PASS'])
        for broken in [log.replace('case_ids=3,6', 'case_ids=6,3'), log.replace('jobs_without_reset=4', 'jobs_without_reset=12'),
                       '\n'.join([*lines.values(), *reversed(details)])]:
            with self.assertRaises(ValueError):
                check_positive('workspace_abort', broken, {}, workspace_bridge=True,
                    require_inplace_lifetime=True, require_workspace_scope=True)
        with self.assertRaises(ValueError):
            check_positive('workspace_abort', log, {}, require_inplace_lifetime=True)

    def test_workspace_batched_audit_and_closure(self):
        path, report, files = self.workspace_fixture()
        record = self.audit_memory(path, report, files)
        self.assertEqual(record['runs'], [('workspace_abort', 1), ('workspace_abort', 7)])
        self.assertEqual(record['positive_invocations'], 14)
        self.assertEqual(record['workspace_abort_positive_initial_resets'], 14)
        closure = merge_records([record, record], ['workspace_abort'], [1, 7])
        self.assertEqual(closure['unique_positive_runs'], 2)
        self.assertEqual(closure['physical_positive_invocations'], 14)
        self.assertEqual(closure['workspace_abort_positive_initial_resets'], 14)
        self.assertEqual(closure['workspace_abort_bridge_seeds'], [1, 7])
        self.assertEqual(len(closure['workspace_abort_case_seed_coverage']), 12)
        for broken in [dict(record, invocations=record['invocations'][:-1]),
                       dict(record, invocations=[x for x in record['invocations'] if x['bridge']]),
                       dict(record, workspace_abort_mode='continuous')]:
            with self.assertRaises(ValueError):
                merge_records([broken], ['workspace_abort'], [1, 7])
        for mode in ['continuous', 'batched']:
            p, r, f = self.workspace_fixture(mode)
            self.assertEqual(self.audit_memory(p, r, f)['positive_invocations'], 2 if mode == 'continuous' else 14)

    def test_workspace_batched_audit_mutations(self):
        path, baseline, files = self.workspace_fixture()
        mutations = []

        def changed(label, fn):
            r = copy.deepcopy(baseline)
            fn(r)
            mutations.append((label, r))

        def remove_case(r):
            removed = r['runs'].pop(0)
            r['stages'] = [s for s in r['stages'] if s['log'] != removed['log']]

        changed('missing case', remove_case)
        changed('duplicate case', lambda r: r['runs'].append(copy.deepcopy(r['runs'][0])))
        changed('selector metadata changed', lambda r: r['runs'][0].update(case_id=2))
        changed('case uses another log', lambda r: r['runs'][0].update(log=r['runs'][1]['log']))
        changed('bridge pretends continuous', lambda r: r['runs'][6].update(bridge=False))
        changed('case AND bridge', lambda r: r['runs'][0].update(bridge=True))
        changed('mode downgrade', lambda r: r.update(workspace_abort_mode='continuous'))
        changed('remove mode field', lambda r: r.pop('workspace_abort_mode'))
        changed('false process summary', lambda r: r.update(positive_invocations=2))
        changed('false reset summary', lambda r: r.update(workspace_abort_positive_initial_resets=2))
        changed('negative selector missing', lambda r: r['negatives'][0].pop('case_id'))
        changed('negative selector wrong', lambda r: r['negatives'][0].update(case_id=6))
        changed('negative wrong directory', lambda r: r['negatives'][0].update(directory=str(path.parent / 'negative_workspace_abort_corrupt_feature')))
        for label, report in mutations:
            with self.subTest(mutation=label), self.assertRaises(ValueError):
                self.audit_memory(path, report, files)
        for old, new in [('"TEST_CASE=1"', '"TEST_CASE=2"'), ('initial_resets=1', 'initial_resets=0'),
                         ('mode=case', 'mode=continuous'), ('FE_INPLACE_LIFETIME ', 'MISSING_LIFETIME '),
                         ('"BRIDGE=1"', '"TEST_CASE=3"')]:
            report, contents = copy.deepcopy(baseline), dict(files)
            selected = report['runs'][6 if 'BRIDGE' in old else 0]
            stage = next(s for s in report['stages'] if s['log'] == selected['log'])
            p = Path(stage['log'])
            contents[p] = contents[p].replace(old.encode(), new.encode())
            stage['sha256'] = hashlib.sha256(contents[p]).hexdigest()
            with self.subTest(log_mutation=old), self.assertRaises(ValueError):
                self.audit_memory(path, report, contents)
        for selector in ['"TEST_CASE=2"', '"BRIDGE=1"']:
            report = copy.deepcopy(baseline)
            report['stages'][-1]['command'][-3] = selector
            with self.assertRaises(ValueError):
                self.audit_memory(path, report, files)

    @staticmethod
    def audit_fixture():
        """All files are in memory: exercise the real auditor without tool runs."""
        root = Path('audit-memory-fixture').resolve()
        snapshot = root / 'snapshot'
        files = {}

        def put(path, text):
            data = text.encode()
            files[Path(path)] = data
            return hashlib.sha256(data).hexdigest()

        sources = {
            'rtl/v1/frontend/mock.sv': put(snapshot / 'rtl/v1/frontend/mock.sv',
                '`include "mock_table.svh"\nmodule mock; endmodule'),
            'rtl/v1/frontend/mock_table.svh': put(snapshot / 'rtl/v1/frontend/mock_table.svh',
                '`include "mock_values.vh"\n// Frozen ROM table.'),
            'rtl/v1/frontend/mock_values.vh': put(snapshot / 'rtl/v1/frontend/mock_values.vh', '// Frozen nested values.'),
            'tb/v1/frontend/kws_fe_csr_tb.sv': put(snapshot / 'tb/v1/frontend/kws_fe_csr_tb.sv',
                '`include "tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh"\nmodule kws_fe_csr_tb; endmodule'),
            'tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh': put(
                snapshot / 'tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh', '// Frozen TB helper.'),
            'scripts/run_kws_fe_regression.py': put(snapshot / 'scripts/run_kws_fe_regression.py',
                "cases = [('csr', 'BAD_EXPECT', 'CSR read mismatch')]\n"),
        }
        oracle = dict(passed=True, checkpoint_sha256=CHECKPOINT, assets={}, sources={})
        fixture_hash = put(root / 'fixtures/control/report.json', json.dumps(oracle))
        report = dict(passed=True, checkpoint_sha256=CHECKPOINT, snapshot=str(snapshot),
                      source_sha256=sources, fixtures={'control': dict(report_sha256=fixture_hash, assets={})},
                      suites=['csr'], seeds=[1, 7], stages=[], runs=[], negatives=[], negative_requested=True)

        def stage(name, command, text, directory=root):
            logfile = directory / (name + '.log')
            report['stages'].append(dict(stage=name, command=command, cwd=str(directory),
                log=str(logfile), sha256=put(logfile, text), exit_code=0, timeout=False))

        for tool in ('xvlog', 'xelab', 'xsim'):
            stage('version_' + tool, [tool + '.bat', '--version'], 'v2021.1')
        hdl = [str(snapshot / p) for p in sources if p.endswith('.sv')]
        stage('compile', ['xvlog.bat', '--sv', '--include', str(snapshot), *hdl],
              '\n'.join(f'Analyzing SystemVerilog file "{p}"' for p in hdl))
        elab = ['kws_fe_csr_tb', '--snapshot', 'csr', '--timescale', '1ns/1ps', '--mt', 'off']
        stage('elab_csr', ['xelab.bat', *elab], 'Running: /tools/xelab.exe ' + ' '.join(elab)
              + '\nBuilt simulation snapshot csr\n')
        marker = 'FE_CSR_PASS checks=220 requests=144 boot=15 jobs=6 results=5 flush_cancel=1 pending=0'
        for seed, injection in [(1, None), (7, None), (1, 'BAD_EXPECT')]:
            plusargs = [f'SEED={seed}'] + ([f'{injection}=1'] if injection else [])
            command = ['xsim.bat', 'csr', '--R', '--onerror', 'quit', '--onfinish', 'quit',
                       '--nosignalhandlers', '--sv_seed', str(seed)]
            for value in plusargs:
                command += ['--testplusarg', f'"{value}"']
            startup = '# xsim {csr}' + ''.join(f' -testplusarg "{value}"' for value in plusargs)
            startup += f' -autoloadwcfg -runall -onfinish quit -onerror quit -nosignalhandlers -sv_seed {seed}\n'
            if injection:
                directory = root / 'negative_csr_bad_expect'
                stage('negative', command, startup + 'Fatal: CSR read mismatch\n', directory)
                report['negatives'].append(dict(suite='csr', injection=injection, expected='CSR read mismatch',
                                               passed=True, directory=str(directory)))
            else:
                directory = root / f'csr_{seed}'
                stage('run', command, startup + marker + '\n', directory)
                report['runs'].append(dict(suite='csr', seed=seed, passed=True, marker=marker,
                                           log=str(directory / 'run.log')))
        return root / 'report.json', report, files

    @staticmethod
    def audit_memory(path, report, files):
        contents = {**files, path: json.dumps(report).encode()}

        def read_bytes(p):
            return contents[p.resolve()]

        def read_text(p, encoding=None, errors=None):
            return read_bytes(p).decode(encoding or 'utf-8', errors or 'strict')

        def is_file(p):
            return p.resolve() in contents

        def stat(p, **kwargs):
            if not is_file(p):
                raise FileNotFoundError(p)
            return SimpleNamespace(st_size=len(read_bytes(p)))

        with patch.object(Path, 'read_bytes', read_bytes), patch.object(Path, 'read_text', read_text), \
                patch.object(Path, 'is_file', is_file), patch.object(Path, 'stat', stat):
            return audit(path)

    def test_audit_include_closure_mutations(self):
        path, baseline, files = self.audit_fixture()
        self.assertTrue(self.audit_memory(path, baseline, files)['passed'])
        snapshot = Path(baseline['snapshot'])
        headers = ['rtl/v1/frontend/mock_table.svh', 'rtl/v1/frontend/mock_values.vh',
                   'tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh']
        for name in headers:
            report = copy.deepcopy(baseline)
            report['source_sha256'].pop(name)
            with self.subTest(omitted_manifest_header=name), self.assertRaisesRegex(ValueError, 'include manifest'):
                self.audit_memory(path, report, files)
        tb_name = 'tb/v1/frontend/kws_fe_csr_tb.sv'
        tb_path = snapshot / tb_name
        additions = [
            ('unlisted local header', 'extra.svh', tb_path.parent / 'extra.svh'),
            ('absolute external header', str(path.parent / 'external.svh'), path.parent / 'external.svh'),
            ('relative external header', '../../../../external.svh', path.parent / 'external.svh'),
        ]
        for label, include_name, include_path in additions:
            report, contents = copy.deepcopy(baseline), dict(files)
            contents[tb_path] += ('\n`include "' + include_name + '"\n').encode()
            contents[include_path] = b'// Unlisted dependency.'
            report['source_sha256'][tb_name] = hashlib.sha256(contents[tb_path]).hexdigest()
            with self.subTest(additional_dependency=label), self.assertRaises(ValueError):
                self.audit_memory(path, report, contents)
        report, contents = copy.deepcopy(baseline), dict(files)
        helper_name = headers[-1]
        external = path.parent / 'external_checker.svh'
        contents[external] = contents[snapshot / helper_name]
        contents[tb_path] = contents[tb_path].replace(helper_name.encode(), str(external).encode())
        report['source_sha256'][tb_name] = hashlib.sha256(contents[tb_path]).hexdigest()
        with self.assertRaisesRegex(ValueError, 'escaped snapshot'):
            self.audit_memory(path, report, contents)
        report, contents = copy.deepcopy(baseline), dict(files)
        unused = 'tb/v1/frontend/unused.svh'
        contents[snapshot / unused] = b'// Never included.'
        report['source_sha256'][unused] = hashlib.sha256(contents[snapshot / unused]).hexdigest()
        with self.assertRaisesRegex(ValueError, 'include manifest'):
            self.audit_memory(path, report, contents)
        # Same basename under both legal search roots must not silently replace
        # the original local include, even if the replacement has equal bytes.
        report, contents = copy.deepcopy(baseline), dict(files)
        contents[snapshot / 'mock_table.svh'] = contents[snapshot / headers[0]]
        with self.assertRaisesRegex(ValueError, 'ambiguous include'):
            self.audit_memory(path, report, contents)

    def test_compile_response_parser(self):
        snapshot = (Path.cwd() / 'build/mock response/snapshot').resolve()
        sources = [snapshot / 'rtl/first.sv', snapshot / 'tb/path with spaces/second.sv']
        data = compile_response_text(sources, snapshot).encode()
        self.assertEqual(parse_compile_response(data, snapshot), sources)
        for broken in [data + b'--define EVIL=1\n', data + data.splitlines(keepends=True)[0],
                       data.replace(b'"', b''), data.replace(b'\n', b'\r\n'), b'\xef\xbb\xbf' + data,
                       b'"relative.sv"\n', ('"' + (snapshot.parent / 'external.sv').as_posix() + '"\n').encode(),
                       ('"' + snapshot.as_posix() + '/../external.sv"\n').encode(),
                       data.replace(b'first.sv', b'first.svh'), data + b'\n',
                       data.replace(b'"\n', b'" --define EVIL=1\n', 1)]:
            with self.subTest(response=broken), self.assertRaises(ValueError):
                parse_compile_response(broken, snapshot)

    def test_audit_compile_response_identity(self):
        path, baseline, files = self.audit_fixture()
        snapshot, root = Path(baseline['snapshot']), path.parent
        stage = baseline['stages'][3]
        sources = [Path(p) for p in stage['command'][4:]]
        response = root / 'compile_sources.f'
        files[response] = compile_response_text(sources, snapshot).encode()
        baseline['compile_response'] = dict(format=COMPILE_SOURCE_FORMAT, path=str(response),
            sha256=hashlib.sha256(files[response]).hexdigest(), sources=[p.as_posix() for p in sources])
        stage['command'] = stage['command'][:4] + ['--file', str(response)]
        runner = 'scripts/run_kws_fe_regression.py'
        files[snapshot / runner] += ("COMPILE_SOURCE_FORMAT = '" + COMPILE_SOURCE_FORMAT + "'\n").encode()
        baseline['source_sha256'][runner] = hashlib.sha256(files[snapshot / runner]).hexdigest()
        self.assertTrue(self.audit_memory(path, baseline, files)['passed'])
        alias = copy.deepcopy(baseline)
        alias['stages'][3]['command'][4:] = ['-f', 'compile_sources.f']
        self.assertTrue(self.audit_memory(path, alias, files)['passed'])
        mutations = []
        def changed(label, fn):
            report = copy.deepcopy(baseline)
            fn(report)
            mutations.append((label, report))
        changed('missing manifest', lambda r: r.pop('compile_response'))
        changed('wrong format', lambda r: r['compile_response'].update(format='free_options'))
        changed('wrong digest', lambda r: r['compile_response'].update(sha256='incorrect'))
        changed('wrong reported list', lambda r: r['compile_response']['sources'].reverse())
        changed('unbound manifest path', lambda r: r['compile_response'].update(path=str(root / 'other.f')))
        changed('response escapes root', lambda r: r['stages'][3]['command'].__setitem__(-1, str(root.parent / 'compile_sources.f')))
        changed('extra option', lambda r: r['stages'][3]['command'].extend(['--define', 'EVIL']))
        changed('unknown response option', lambda r: r['stages'][3]['command'].__setitem__(4, '--unknown'))
        changed('direct argv downgrade', lambda r: r['stages'][3].update(command=stage['command'][:4] + list(map(str, sources))))
        for label, report in mutations:
            with self.subTest(mutation=label), self.assertRaises(ValueError):
                self.audit_memory(path, report, files)
        for content in [files[response] + b'--define EVIL=1\n', files[response] + files[response].splitlines(keepends=True)[0],
                        compile_response_text(sources[:-1], snapshot).encode(),
                        ('"' + (root.parent / 'external.sv').as_posix() + '"\n').encode(),
                        compile_response_text(list(reversed(sources)), snapshot).encode()]:
            report, contents = copy.deepcopy(baseline), dict(files)
            contents[response] = content
            with self.subTest(tamper=content), self.assertRaisesRegex(ValueError, 'manifest/hash'):
                self.audit_memory(path, report, contents)
            report['compile_response']['sha256'] = hashlib.sha256(content).hexdigest()
            with self.subTest(rehashed=content), self.assertRaises(ValueError):
                self.audit_memory(path, report, contents)
        report, contents = copy.deepcopy(baseline), dict(files)
        contents[response] = compile_response_text(list(reversed(sources)), snapshot).encode()
        report['compile_response'].update(sha256=hashlib.sha256(contents[response]).hexdigest(),
            sources=[p.as_posix() for p in reversed(sources)])
        with self.assertRaisesRegex(ValueError, 'source order'):
            self.audit_memory(path, report, contents)

    def test_audit_stage_identity_mutations(self):
        path, baseline, files = self.audit_fixture()
        self.assertEqual(self.audit_memory(path, baseline, files)['runs'], [('csr', 1), ('csr', 7)])
        mutations = []

        def changed(label, mutate):
            record = copy.deepcopy(baseline)
            mutate(record)
            mutations.append((label, record))

        def reuse_seed_one(r):
            r['runs'][1] = dict(r['runs'][0], seed=7)
            stages = [s for s in r['stages'] if s['stage'] == 'run']
            stages[1].clear()
            stages[1].update(copy.deepcopy(stages[0]))

        def swap_run_logs(r):
            r['runs'][0]['log'], r['runs'][1]['log'] = r['runs'][1]['log'], r['runs'][0]['log']

        changed('seed7 reuses seed1 run AND stage', reuse_seed_one)
        changed('swapped seed logs', swap_run_logs)
        changed('same log reused without duplicate stage', lambda r: r['runs'][1].update(log=r['runs'][0]['log']))
        changed('missing versions', lambda r: r.update(stages=[s for s in r['stages'] if not s['stage'].startswith('version_')]))
        changed('wrong version tool', lambda r: r['stages'][0].update(command=['xsim.bat', '--version']))
        changed('duplicate stage', lambda r: r['stages'].append(copy.deepcopy(r['stages'][0])))
        changed('extra stage', lambda r: r['stages'].append(dict(r['stages'][0], stage='unexpected')))
        changed('missing run stage', lambda r: r['stages'].pop(5))
        changed('missing run claim', lambda r: r['runs'].pop())
        changed('outside log root', lambda r: r['stages'][5].update(cwd=str(path.parent.parent),
                                                                 log=str(path.parent.parent / 'run.log')))
        changed('compile outside snapshot', lambda r: r['stages'][3]['command'].__setitem__(4, 'old_revision.sv'))
        changed('compile missing source', lambda r: r['stages'][3]['command'].pop())
        changed('wrong elab top', lambda r: r['stages'][4]['command'].__setitem__(1, 'wrong_top'))
        changed('wrong elab snapshot', lambda r: r['stages'][4]['command'].__setitem__(3, 'wrong_snapshot'))
        changed('wrong run suite', lambda r: r['stages'][5]['command'].__setitem__(1, 'log'))
        changed('wrong run seed', lambda r: r['stages'][5]['command'].__setitem__(9, '7'))
        changed('wrong run SEED plusarg', lambda r: r['stages'][5]['command'].__setitem__(11, '"SEED=7"'))
        changed('negative command lost', lambda r: r['stages'][-1].update(command=[]))
        changed('negative injection lost', lambda r: r['stages'][-1].update(command=r['stages'][-1]['command'][:-2]))
        changed('negative wrong injection', lambda r: r['stages'][-1]['command'].__setitem__(-1, '"WRONG=1"'))
        for label, report in mutations:
            with self.subTest(mutation=label), self.assertRaises(ValueError):
                self.audit_memory(path, report, files)

    def test_audit_actual_log_identity_mutations(self):
        path, baseline, files = self.audit_fixture()
        cases = [
            (5, '"SEED=1"', '"SEED=7"'), (5, '-sv_seed 1', '-sv_seed 7'),
            (5, '{csr}', '{log}'), (5, '# xsim ', '# missing_xsim '),
            (7, '"BAD_EXPECT=1"', '"WRONG=1"'), (7, ' -testplusarg "BAD_EXPECT=1"', ''),
            (4, 'kws_fe_csr_tb', 'wrong_top'), (4, 'Built simulation snapshot csr', 'Built simulation snapshot wrong'),
            (3, 'mock.sv', 'old_revision.sv'),
        ]
        for stage_index, old, new in cases:
            report, contents = copy.deepcopy(baseline), dict(files)
            stage = report['stages'][stage_index]
            logfile = Path(stage['log'])
            contents[logfile] = contents[logfile].replace(old.encode(), new.encode())
            self.assertNotEqual(contents[logfile], files[logfile])
            stage['sha256'] = hashlib.sha256(contents[logfile]).hexdigest()
            with self.subTest(stage=stage_index, old=old, new=new), self.assertRaises(ValueError):
                self.audit_memory(path, report, contents)
        report, contents = copy.deepcopy(baseline), dict(files)
        stage = report['stages'][5]
        logfile = Path(stage['log'])
        contents[logfile] += contents[logfile].splitlines(keepends=True)[0]
        stage['sha256'] = hashlib.sha256(contents[logfile]).hexdigest()
        with self.assertRaises(ValueError):
            self.audit_memory(path, report, contents)

    def test_audit_legacy_negative_directory(self):
        path, report, files = self.audit_fixture()
        stage = report['stages'][-1]
        old_log = Path(stage['log'])
        directory = path.parent / 'negative_bad_expect'
        new_log = directory / 'negative.log'
        files[new_log] = files.pop(old_log)
        stage.update(cwd=str(directory), log=str(new_log))
        report['negatives'][0]['directory'] = str(directory)
        self.assertEqual(self.audit_memory(path, report, files)['negatives'], [('csr', 'BAD_EXPECT')])

    def test_same_revision_closure(self):
        source = {'rtl/v1/frontend/a.sv': 'a', 'rtl/v1/frontend/t.svh': 'b',
                  'rtl/kws/control/abi2_axil_adapter.sv': 'adapter'}
        one = dict(passed=True, source_sha256=source, runs=[('memory', 1), ('memory', 7)], negatives=[])
        two = dict(passed=True, source_sha256=source, runs=[('log', 1), ('log', 7)], negatives=[('log', 'BAD_EXPECT')])
        result = merge_records([one, two], ['memory', 'log'], [1, 7])
        self.assertEqual(result['unique_positive_runs'], 4)
        windows = dict(two, source_sha256={p.replace('/', '\\'): h for p, h in source.items()})
        self.assertEqual(merge_records([one, windows], ['memory', 'log'], [1, 7])['unique_positive_runs'], 4)
        self.assertEqual(merge_records([one, two, one], ['memory', 'log'], [1, 7])['unique_positive_runs'], 4)
        for changed in [dict(two, source_sha256={**source, 'rtl/v1/frontend/a.sv': 'changed'}),
                        dict(two, source_sha256={**source, 'rtl/kws/control/abi2_axil_adapter.sv': 'changed'}),
                        dict(two, source_sha256={p: h for p, h in source.items() if 'abi2_axil_adapter' not in p}),
                        dict(two, source_sha256={'rtl/v1/frontend/a.sv': 'a'}),
                        dict(two, runs=[('log', 1)]), dict(two, negatives=[]), dict(two, passed=False)]:
            with self.subTest(record=changed), self.assertRaises(ValueError):
                merge_records([one, changed], ['memory', 'log'], [1, 7])
        historical = merge_records([one, dict(two, negatives=[])], ['memory', 'log'], [1, 7], {})
        self.assertEqual(historical['unique_negative_cases'], 0)
        with self.assertRaises(ValueError):
            merge_records([one, two], ['memory', 'log'], [1, 7], {('log', 'BAD_EXPECT'): 'wrong checker'})

    def test_capability_policy_and_same_rtl_downgrade(self):
        policy_bytes = Path(__file__).with_name('run_kws_fe_regression.py').read_bytes()
        self.assertEqual(frozen_capability_policy(policy_bytes.decode()), CAPABILITY_POLICY)
        self.assertEqual(set(CAPABILITY_POLICY), set(SUITES))
        old_policy = b'cases = []\n'
        self.assertIsNone(frozen_capability_policy(old_policy.decode()))
        for broken in ['CAPABILITY_POLICY = {}', 'CAPABILITY_POLICY = {"unknown": []}',
                       'CAPABILITY_POLICY = {"fft": ["made_up"]}',
                       'CAPABILITY_POLICY = {"fft": ["fft_next_cancel_v1", "fft_next_cancel_v1"]}',
                       'CAPABILITY_POLICY = {"fft": []}\nCAPABILITY_POLICY = {"fft": []}']:
            with self.subTest(source=broken), self.assertRaises(ValueError):
                frozen_capability_policy(broken)
        hdl = {'rtl/v1/frontend/a.sv': 'rtl', 'rtl/kws/control/abi2_axil_adapter.sv': 'adapter'}
        def record(suite, runner_bytes, capabilities):
            return dict(passed=True, source_sha256={**hdl, 'scripts/run_kws_fe_regression.py':
                hashlib.sha256(runner_bytes).hexdigest()}, runs=[(suite, 1), (suite, 7)], negatives=[],
                verified_capabilities=[dict(suite=suite, seed=seed, capabilities=capabilities, invocation_count=1)
                                       for seed in (1, 7)])
        old_fft = record('fft', old_policy, [])
        current_memory = record('memory', policy_bytes, [])
        records = [old_fft, current_memory]
        negative, policy, _ = bind_closure_policy(records, policy_bytes)
        with self.assertRaisesRegex(ValueError, 'missing verified capabilities for fft'):
            merge_records(records, ['fft', 'memory'], [1, 7], negative, policy)
        with self.assertRaisesRegex(ValueError, 'current capability policy'):
            bind_closure_policy(records, old_policy)
        with self.assertRaisesRegex(ValueError, 'not captured'):
            bind_closure_policy(records, policy_bytes + b'\n')
        negative, policy, _ = bind_closure_policy(records, old_policy, historical=True)
        historical = merge_records(records, ['fft', 'memory'], [1, 7], negative, policy, historical=True)
        self.assertEqual(historical['closure_scope'], 'historical')
        self.assertFalse(historical['capability_policy_present'])
        self.assertFalse(historical['full_current_validation_matrix'])
        current_fft = record('fft', policy_bytes, list(CAPABILITY_POLICY['fft']))
        negative, policy, _ = bind_closure_policy([current_fft, current_memory], policy_bytes)
        good = merge_records([current_fft, current_memory], ['fft', 'memory'], [1, 7], negative, policy)
        self.assertEqual(good['closure_scope'], 'current')
        self.assertFalse(good['full_current_validation_matrix'])  # Only two suites.
        for missing in [dict(current_fft, verified_capabilities=current_fft['verified_capabilities'][:1]),
                        dict(current_fft, verified_capabilities=[]),
                        record('fft', policy_bytes, ['fft_next_cancel_v1'])]:
            with self.assertRaisesRegex(ValueError, 'missing verified capabilities for fft'):
                merge_records([missing, current_memory], ['fft', 'memory'], [1, 7], negative, policy)
        with self.assertRaisesRegex(ValueError, 'downgraded'):
            merge_records(records, ['fft', 'memory'], [1, 7], {}, None)

    def test_real_workspace_abort_recoveries(self):
        marker = 'FE_WORKSPACE_ABORT_PASS cases=6 aborts=6 recoveries=6 full_feature_bytes=24240 aligned=6 aligned_write=5 aligned_mul=1 local_requests=6610403 local_responses=6610403 pending=0'
        traffic = 'FE_WORKSPACE_ABORT_TRAFFIC starts=12 core_results=12 PCM=192000 AR=3012 R=48000 AW=198 W=3030 B=198 retired=3041 reset=0 flush=0'
        mul_marker = 'FE_WORKSPACE_ABORT_MUL accepted=6842076 responses=6842076 peak=4 pending=0'
        cases = []
        for case, (prefix, muls) in enumerate(zip((1, 515, 9730, 10736, 10777, 514), (1, 484, 9698, 11196, 11197, 484)), 1):
            op, kind = (2, 'mul') if case == 6 else (case, 'write')
            cw, rw = (8, 9) if case % 2 else (9, 8)
            cases.append(f'FE_WORKSPACE_ABORT_CASE case={case} kind={kind} op={op} cancel_wave={cw} recovery_wave={rw} cancelled_requests={prefix} cancelled_retired={op-1} cancelled_mul={muls} recovery_requests=1096355 recovery_retired=505 recovery_mul=1134836 bytes=4040')
        valid = '\n'.join([marker, traffic, mul_marker] + cases)
        self.assertEqual(check_positive('workspace_abort', valid, {}), marker)
        lifetime = 'FE_INPLACE_LIFETIME jobs=12 successes=6 aborted=6 frames=606 fft_stages=5454 fft_pairs=1396224 frame_writes=310272 fft_reads=2792448 fft_writes=2792448 power_reads=155742 power_writes=155742 mel_reads=298758 mel_writes=24240 log_reads=24240 feature_writes=24240 accepted=6610403 responses=6610403 pending=0'
        single = valid + '\n' + lifetime
        self.assertEqual(check_positive('workspace_abort', single, {}, require_inplace_lifetime=True), marker)
        for broken in [valid, single.replace('fft_pairs=1396224', 'fft_pairs=1'),
                       single.replace('mel_reads=298758', 'mel_reads=298757'), single + '\n' + lifetime]:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('workspace_abort', broken, {}, require_inplace_lifetime=True)
        for broken in [valid.replace(cases[2], ''), valid.replace('aligned=6', 'aligned=1'),
                       valid.replace('reset=0', 'reset=1'), valid.replace('cancelled_retired=4', 'cancelled_retired=3'),
                       valid + '\n' + cases[0], valid.replace('PCM=192000', 'PCM=16000'),
                       valid.replace('responses=6842076', 'responses=6842075'), valid.replace('peak=4', 'peak=0'),
                       valid.replace('kind=mul', 'kind=write'), valid.replace('cancel_wave=9 recovery_wave=8', 'cancel_wave=9 recovery_wave=9')]:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('workspace_abort', broken, {})

    def test_single_scratch_lifetime_counts(self):
        marker = 'FE_WORKSPACE_INPLACE_PASS accepted=33009 completed=32985 cancelled=24 core=32898 transport=87 errors=48 pending=0'
        counts = 'FE_WORKSPACE_INPLACE_COUNTS logical_banks=5 physical_banks=2 scratch_banks=1 alias_checks=16 lifecycle_frames=3 phase_reads=16234 invalid_writes=25 recoveries=24 flush=12 reset=12 latency_checks=33009 handoffs=174 queued_aliases=4'
        lifetime = 'FE_WORKSPACE_INPLACE_LIFETIME fft_stages=27 fft_reads=13824 fft_overwrites=13824 power_reads=771 power_overwrites=771 mel_reads=1479 mel_overwrites=120 log_reads=120 window_writes=1536 feature_writes=120'
        cover = 'FE_WORKSPACE_INPLACE_COVER response_stalls=1 request_stalls=1 alias_busy=1 live_bank=1 scope=mock_core_transport_real_single_scratch_lifetime'
        valid = '\n'.join([marker, counts, lifetime, cover])
        self.assertEqual(check_positive('workspace_inplace', valid, {}), marker)
        for broken in [marker, valid.replace(lifetime, ''), valid.replace('fft_overwrites=13824', 'fft_overwrites=0'),
                       valid.replace('mel_reads=1479', 'mel_reads=493'), valid.replace('scratch_banks=1', 'scratch_banks=2'),
                       valid.replace('request_stalls=1', 'request_stalls=0'), valid.replace('queued_aliases=4', 'queued_aliases=0'),
                       valid + '\n' + counts, valid.replace('cancelled=24', 'cancelled=23')]:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('workspace_inplace', broken, {})

    def test_historical_negative_matrix(self):
        self.assertEqual(frozen_negative_cases(Path(__file__).with_name('run_kws_fe_regression.py').read_text()), NEGATIVES)
        old = "def main():\n    cases = [('csr', 'BAD_EXPECT', 'CSR read mismatch')]\n"
        self.assertEqual(set(frozen_negative_cases(old)), {('csr', 'BAD_EXPECT')})
        for broken in ['', old + "cases=[]\n", old.replace('CSR read mismatch', 'unrelated fatal'),
                       old.replace("('csr', 'BAD_EXPECT', 'CSR read mismatch')", "('csr',)")]:
            with self.subTest(source=broken), self.assertRaises(ValueError):
                frozen_negative_cases(broken)

    def test_fft_next_required_and_legacy(self):
        old = 'FE_FFT_PASS frames=267 abort=12 flush=12 reset=2 errors=9 readbacks=136704 req_stalls=1 rsp_stalls=1 cycles_min=1 cycles_max=2 pending=0'
        marker = 'FE_FFT_PASS frames=272 abort=17 flush=12 reset=2 errors=9 readbacks=139264 req_stalls=1 rsp_stalls=1 cycles_min=1 cycles_max=2 pending=0'
        cover = 'FE_FFT_NEXT_CANCEL checks=5 recoveries=5 pending=0'
        self.assertEqual(check_positive('fft', old, {'frames': 232}), old)
        valid = marker + '\n' + cover
        self.assertEqual(check_positive('fft', valid, {'frames': 232}, require_fft_next=True), marker)
        for broken in [old, marker, valid.replace('checks=5', 'checks=4'), valid.replace('recoveries=5', 'recoveries=4'),
                       valid + '\n' + cover, valid.replace('abort=17', 'abort=12')]:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('fft', broken, {'frames': 232}, require_fft_next=True)

    def test_frame_next_required_and_legacy(self):
        old = 'FE_FRAME_PASS frames=1235 abort=9 flush=9 errors=5 readbacks=18944 reads=1 writes=1 acks=1 pending=0'
        marker = 'FE_FRAME_PASS frames=1239 abort=13 flush=9 errors=5 readbacks=18944 reads=1 writes=1 acks=1 pending=0'
        cover = 'FE_FRAME_NEXT_CANCEL checks=4 recoveries=4 pending=0'
        self.assertEqual(check_positive('frame', old, {}), old)
        valid = marker + '\n' + cover + '\n' + FRAME_NEXT_DETAILS
        self.assertEqual(check_positive('frame', valid, {}, require_frame_next=True), marker)
        for broken in [old, marker, valid.replace('checks=4', 'checks=3'), valid.replace('recoveries=4', 'recoveries=3'),
                       valid + '\n' + cover, valid.replace('abort=13', 'abort=9'),
                       valid.replace('frames=1239', 'frames=1235'), valid.replace('readbacks=18944', 'readbacks=20992'),
                       valid.replace(FRAME_NEXT_DETAILS, ''), valid + '\n' + FRAME_NEXT_DETAILS.splitlines()[0],
                       valid.replace('index=479 reads=480', 'index=478 reads=480'),
                       valid.replace('index=480 reads=480 writes=481', 'index=480 reads=480 writes=480'),
                       valid.replace('recovery_acks=512', 'recovery_acks=511')]:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('frame', broken, {}, require_frame_next=True)

    def test_read_poison_required_and_legacy(self):
        markers = {
            'fft': 'FE_FFT_PASS frames=267 abort=12 flush=12 reset=2 errors=9 readbacks=136704 req_stalls=1 rsp_stalls=1 cycles_min=1 cycles_max=2 pending=0',
            'power_mel': 'FE_PM_PASS chain_frames=232 power_jobs=239 mel_jobs=261 abort=11 flush=11 reset=2 errors=12 readbacks=71863 stalls=1 pending=0',
            'pcm_int8': 'FE_PCM_INT8_PASS chain_frames=232 log_jobs=255 abort=7 flush=7 reset=2 errors=7 byte_readbacks=10200 layout_bytes=8080 stalls=1 pending=0',
        }
        for suite, marker in markers.items():
            cover = READ_POISON_MARKERS[suite]
            self.assertEqual(check_positive(suite, marker, {'frames': 232}), marker)
            valid = marker + '\n' + cover
            self.assertEqual(check_positive(suite, valid, {'frames': 232}, require_read_poison=True), marker)
            for broken in [marker, valid + '\n' + cover, valid.replace('new_issues=0', 'new_issues=1'),
                           valid.replace('bad_tags=', 'missing_tags='), valid.replace('recoveries=', 'missing_recoveries=')]:
                with self.subTest(suite=suite, log=broken), self.assertRaises(ValueError):
                    check_positive(suite, broken, {'frames': 232}, require_read_poison=True)

    def test_audit_leaf_requirement_from_frozen_tb(self):
        markers = {
            'frame': 'FE_FRAME_PASS frames=1235 abort=9 flush=9 errors=5 readbacks=18944 reads=1 writes=1 acks=1 pending=0',
            'fft': 'FE_FFT_PASS frames=267 abort=12 flush=12 reset=2 errors=9 readbacks=136704 req_stalls=1 rsp_stalls=1 cycles_min=1 cycles_max=2 pending=0',
            'power_mel': 'FE_PM_PASS chain_frames=232 power_jobs=239 mel_jobs=261 abort=11 flush=11 reset=2 errors=12 readbacks=71863 stalls=1 pending=0',
            'pcm_int8': 'FE_PCM_INT8_PASS chain_frames=232 log_jobs=255 abort=7 flush=7 reset=2 errors=7 byte_readbacks=10200 layout_bytes=8080 stalls=1 pending=0',
        }
        for suite, marker in markers.items():
            cover = ('FE_FRAME_NEXT_CANCEL checks=4 recoveries=4 pending=0\n' + FRAME_NEXT_DETAILS
                     if suite == 'frame' else READ_POISON_MARKERS[suite])
            path, original, oldfiles = self.audit_fixture()
            top, profile = SUITES[suite]
            def rename(value):
                return value.replace('kws_fe_csr_tb', top).replace('csr', suite)
            report = json.loads(rename(json.dumps(original)))
            files = {Path(rename(str(p))): rename(data.decode()).encode() for p, data in oldfiles.items()}
            snapshot = Path(report['snapshot'])
            report.update(negative_requested=False, negatives=[])
            report['stages'] = [stage for stage in report['stages'] if stage['stage'] != 'negative']
            files[snapshot / 'scripts/run_kws_fe_regression.py'] = b'cases = []\n'
            fixture = path.parent / 'fixtures' / profile / 'report.json'
            files[fixture] = json.dumps(dict(passed=True, checkpoint_sha256=CHECKPOINT,
                                            files={}, sources={}, frames=232)).encode()
            report['fixtures'] = {profile: dict(report_sha256=hashlib.sha256(files[fixture]).hexdigest(), assets={})}
            for run in report['runs']:
                logfile = Path(run['log'])
                files[logfile] = (files[logfile].decode().split('FE_CSR_PASS')[0] + marker + '\n').encode()
                run['marker'] = marker
            def rehash():
                for name in report['source_sha256']:
                    report['source_sha256'][name] = hashlib.sha256(files[snapshot / name]).hexdigest()
                for stage in report['stages']:
                    stage['sha256'] = hashlib.sha256(files[Path(stage['log'])]).hexdigest()
            rehash()
            self.assertTrue(self.audit_memory(path, report, files)['passed'])
            tb = snapshot / 'tb/v1/frontend' / (top + '.sv')
            files[tb] += ('\n// ' + cover.split()[0] + ' \n').encode()
            if suite == 'frame':
                files[tb] += b'// FE_FRAME_NEXT_CANCEL_CASE \n'
                updated_marker = marker.replace('frames=1235 abort=9', 'frames=1239 abort=13')
                for run in report['runs']:
                    files[Path(run['log'])] = files[Path(run['log'])].replace(marker.encode(), updated_marker.encode())
                    run['marker'] = updated_marker
            rehash()
            with self.subTest(suite=suite), self.assertRaisesRegex(ValueError, 'read response poison coverage|FRAME NEXT cancellation coverage'):
                self.audit_memory(path, report, files)
            for run in report['runs']:
                files[Path(run['log'])] += (cover + '\n').encode()
            rehash()
            self.assertTrue(self.audit_memory(path, report, files)['passed'])

    def test_workspace_alias_counts(self):
        marker = 'FE_WORKSPACE_ALIAS_PASS accepted=32814 completed=32800 cancelled=14 core=32715 transport=85 errors=28 pending=0'
        counts = 'FE_WORKSPACE_ALIAS_COUNTS logical_banks=5 physical_banks=3 aliases=2 lifecycle_frames=3 phase_reads=16234 invalid_writes=17 recoveries=14 flush=7 reset=7 latency_checks=32814 handoffs=170 live_bank=65444'
        cover = 'FE_WORKSPACE_ALIAS_COVER response_stalls=1 alias_busy=1 scope=mock_core_transport_real_shared_ram_router'
        valid = '\n'.join([marker, counts, cover])
        self.assertEqual(check_positive('workspace_alias', valid, {}), marker)
        for broken in [marker, valid.replace('cancelled=14', 'cancelled=0'),
                       valid.replace('phase_reads=16234', 'phase_reads=1'), valid.replace('alias_busy=1', 'alias_busy=0'),
                       valid + '\n' + counts, valid.replace('scope=mock_core', 'scope=real_core')]:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('workspace_alias', broken, {})

    def test_mel_x_guard_required(self):
        marker = 'FE_MEL_RAM_PASS starts=52 results=50 successes=30 aborts=8 errors=12 flushes=2 pending=0'
        counts = 'FE_MEL_RAM_COUNTS requests=27316 responses=27316 reads=25636 writes=1680 ram_reads=27316 ram_writes=27714 clears=2080 commits=25634 last_commits=50 pending=0'
        cover = 'FE_MEL_RAM_BOUNDARIES tail=4 write=12 ack=12 aligned_faults=6 first_prefetch=48 next_prefetch=1632 last_ack=36 zero=40 readbacks=1200 req_stalls=1 rsp_stalls=1'
        valid = '\n'.join([marker, counts, cover, 'FE_MEL_RAM_X_GUARD probes=56'])
        self.assertEqual(check_positive('mel_ram', valid, {}, require_mel_x=True), marker)
        for broken in [valid.replace('FE_MEL_RAM_X_GUARD probes=56', ''), valid.replace('probes=56', 'probes=55')]:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('mel_ram', broken, {}, require_mel_x=True)

    def test_shared_job_conservation(self):
        marker = 'FE_JOB_PASS jobs=5 frames=505 bytes=20200 abort=5 flush=1 reset=1 errors=12 last_ack_holds=5 stalls=1 pending=0'
        lines = [f'FE_JOB_MUL job={k} requests=1134836 responses=1134836 pending=0' for k in range(1, 6)]
        valid = '\n'.join(lines + [marker])
        self.assertEqual(check_positive('job', valid, {}, require_job_mul=True), marker)
        for broken in [marker, valid.replace(lines[2], ''), valid.replace('responses=1134836', 'responses=1134835'),
                       valid + '\n' + lines[0], valid.replace('job=5', 'job=6')]:
            with self.subTest(log=broken), self.assertRaises(ValueError):
                check_positive('job', broken, {}, require_job_mul=True)

    def test_sequencer_conservation(self):
        valid = 'FE_SEQ_PASS full_jobs=19 mutations=640 checks=677 stalls=1 pending=0'
        self.assertEqual(check_positive('sequencer', valid, {}), valid)
        for old, new in [('full_jobs=19', 'full_jobs=1'), ('checks=677', 'checks=1'),
                         ('mutations=640', 'mutations=0'), ('stalls=1', 'stalls=0'), ('pending=0', 'pending=1')]:
            with self.subTest(old=old), self.assertRaises(ValueError):
                check_positive('sequencer', valid.replace(old, new), {})

    def test_positive_diagnostics_and_duplicate(self):
        valid = 'FE_MEMORY_PASS checks=18 flush=1 reset=1 pending=0'
        for suffix in ['\n' + valid, '\nFatal: hidden', '\nWARNING: hidden', '\nOTHER_PASS count=1']:
            with self.subTest(suffix=suffix), self.assertRaises(ValueError):
                check_positive('memory', valid + suffix, {})

    def test_negative_identity_on_fatal_line(self):
        check_negative('run -all\nFatal: tail feature oracle mismatch case=0 byte=0\nexit 0', 'tail feature oracle mismatch')
        cases = [
            'INFO: tail feature oracle mismatch\nFatal: unrelated fatal',
            'Fatal: tail feature oracle mismatch\nFATAL_ERROR secondary failure',
            'Fatal: tail feature oracle mismatch\nERROR: secondary failure',
            'Fatal: tail feature oracle mismatch\nWARNING: fixture missing',
            'Fatal: tail feature oracle mismatch\nFE_CONTROL_TAIL_PASS count=1',
            'Fatal: tail feature oracle mismatch\nFatal: tail feature oracle mismatch',
            'tail feature oracle mismatch',
        ]
        for log in cases:
            with self.subTest(log=log), self.assertRaises(ValueError):
                check_negative(log, 'tail feature oracle mismatch')


if __name__ == '__main__':
    unittest.main()
