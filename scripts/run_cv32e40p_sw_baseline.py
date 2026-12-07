#!/usr/bin/env python3
"""Build and run exact bit-for-bit 69-op W8A8 KWS software baseline on REAL CV32E40P RTL.

Measures hardware `mcycle` and `minstret` CSR counts on the actual CV32E40P
RV32IMC core executing 1 steady-state full-context causal streaming frame
(frame n=216 of frozen VB31/VP31 session0) with exact ABI2 W8A8 arithmetic
(INT32 MAC + INT64 affine + signed RNE + sat8 + sliding GAP + FC), verifies
all 12 INT8 output logits match the golden reference 100% bit-for-bit, and
computes exact hardware speedup vs. SA-SDCIM NPU.
"""
from __future__ import annotations

import hashlib
import json
import re
import struct
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[2] if Path(__file__).parent.name == "research" else Path(__file__).resolve().parents[1]
MAIN_ROOT = Path(r"E:\24212020150\intern\achieve_memory")
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.kws_causal_fast_reference import FastCausalReference, affine, rne64, sat8

ZIG_EXE = MAIN_ROOT / "build/str220/toolchain/ziglang/zig.exe"
XSIM_BIN = Path(r"E:\vivado2021.1\Vivado\2021.1\bin")
VB31_BUNDLE = MAIN_ROOT / "build/kws_v3/model_r1/canonical"
SESSION0_INPUT = MAIN_ROOT / "build/kws_v3/stream_r1/fixture/session0_input.mem"
OUT_DIR = ROOT / "docs/verification/cv32e40p_sw_baseline"
BUILD_DIR = ROOT / "build/cv32e40p_sw_baseline"

CV32E40P_RTL_FILES = [
    "soc/pulp_npu_v2/rtl/fpnew/src/fpnew_pkg.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/include/cv32e40p_apu_core_pkg.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/include/cv32e40p_pkg.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/bhv/cv32e40p_sim_clock_gate.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_aligner.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_alu.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_alu_div.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_apu_disp.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_compressed_decoder.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_controller.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_cs_registers.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_decoder.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_ex_stage.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_ff_one.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_fifo.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_hwloop_regs.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_id_stage.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_if_stage.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_int_controller.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_load_store_unit.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_mult.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_obi_interface.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_popcnt.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_prefetch_buffer.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_prefetch_controller.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_register_file_latch.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_sleep_unit.sv",
    "soc/pulp_npu_v2/rtl/cv32e40p/rtl/cv32e40p_core.sv",
    "tb/v1/soc/cv32e40p_kws_bench_tb.sv",
]


def load_session0_frames(n_frames: int = 220) -> np.ndarray:
    """Load real frozen INT8 [40, n_frames] input features from session0_input.mem."""
    vals = []
    for ln in SESSION0_INPUT.read_text().splitlines():
        s = ln.strip()
        if not s:
            continue
        v = int(s, 16)
        if v >= 128:
            v -= 256
        vals.append(v)
        if len(vals) >= 40 * n_frames:
            break
    arr = np.array(vals[:40 * n_frames], dtype=np.int8).reshape(n_frames, 40).T
    return arr  # [40, n_frames]


@torch.inference_mode()
def capture_steady_state_frame(model: FastCausalReference, feats: np.ndarray, target_n: int = 216):
    """Run exact causal streaming graph up to target_n and capture all 69 nodes' tensors."""
    values = {"input": feats[None, None]}  # [1, 1, 40, T]
    gap_prev_sum = None
    gap_old_col = None
    for node in model.nodes:
        spec, kind = node["spec"], node["op"]
        args = [values[name] for name in node["inputs"]]
        if kind == "conv2d":
            weight = model.weights[node["name"]]
            ph, pw = spec["padding"]
            dw = spec["dilation"][1]
            left, right = ((dw * (weight.shape[-1] - 1), 0) if spec.get("causal_w", False) else (pw, pw))
            a = F.pad(torch.from_numpy(args[0].astype(np.float64)), (left, right, ph, ph))
            y = F.conv2d(a, weight, stride=tuple(spec["stride"]), dilation=tuple(spec["dilation"]),
                         groups=spec["groups"]).numpy().astype(np.int64)
            bias = model.ref(spec["bias"]).astype(np.int64)[None, :, None, None]
            q = spec["requant"]
            mult = model.ref(q["multiplier"]).astype(np.int64)[None, :, None, None]
            shift = model.ref(q["shift"]).astype(np.int64)[None, :, None, None]
            out = sat8(rne64(affine(y + bias, mult), shift), relu=spec["relu"])
        elif kind == "avg_pool2d":
            kh, kw = spec["kernel_size"]
            sh, sw = spec["stride"]
            q = spec["requant"]
            m_val = int(model.ref(q["multiplier"]))
            s_val = int(model.ref(q["shift"]))
            if kw == 101:
                # Sliding GAP sum before frame target_n: sum over [target_n - 101, target_n - 1]
                src = args[0][0, :, 0, :].astype(np.int64)  # [32, T]
                gap_prev_sum = src[:, target_n - 101:target_n].sum(axis=1).astype(np.int32)
                gap_old_col = src[:, target_n - 101].astype(np.int8)
                cs = np.cumsum(np.pad(args[0].astype(np.int64), ((0, 0), (0, 0), (0, 0), (1, 0))), axis=-1)
                y = cs[:, :, :, 101:] - cs[:, :, :, :-101]
                out_valid = sat8(rne64(affine(y, m_val), s_val), relu=False)
                out = np.zeros((1, out_valid.shape[1], out_valid.shape[2], feats.shape[1]), dtype=np.int8)
                out[:, :, :, 100:] = out_valid
            else:
                a = args[0].astype(np.int64)
                oh, ow = (a.shape[2] - kh) // sh + 1, (a.shape[3] - kw) // sw + 1
                y = np.zeros((1, a.shape[1], oh, ow), np.int64)
                for h in range(kh):
                    for w in range(kw):
                        y += a[:, :, h:h + oh * sh:sh, w:w + ow * sw:sw]
                out = sat8(rne64(affine(y, m_val), s_val), relu=False)
        elif kind == "add":
            shifts = [int(model.ref(q["shift"])) for q in spec["requants"]]
            common = max(shifts)
            coeffs = [int(model.ref(q["multiplier"])) << (common - s) for q, s in zip(spec["requants"], shifts)]
            total = sum(a.astype(np.int64) * c for a, c in zip(args, coeffs))
            out = sat8(rne64(total, common), relu=spec["relu"])
        else:
            raise ValueError(kind)
        values[node["name"]] = out
    return values, gap_prev_sum, gap_old_col


def c_array_i8(arr: np.ndarray) -> str:
    return ",".join(str(int(x)) for x in arr.reshape(-1))


def c_array_i32(arr: np.ndarray) -> str:
    return ",".join(str(int(x)) for x in arr.reshape(-1))


def c_array_i64(arr: np.ndarray) -> str:
    return ",".join(f"{int(x)}LL" for x in arr.reshape(-1))


def generate_c_benchmark(model: FastCausalReference, values: dict, gap_prev_sum: np.ndarray,
                         gap_old_col: np.ndarray, target_n: int, out_dir: Path) -> None:
    """Emit self-contained RV32IMC C code executing ALL 69 ops of frame target_n bit-exact."""
    tensor_names = ["input"] + [n["name"] for n in model.nodes]
    tid_map = {name: i for i, name in enumerate(tensor_names)}

    # Determine each tensor's [C, H] and max history tap depth needed for frame target_n
    t_ch = {}
    t_h = {}
    t_hist = {name: 1 for name in tensor_names}
    for name in tensor_names:
        arr = values[name]  # [1, C, H, T]
        t_ch[name] = int(arr.shape[1])
        t_h[name] = int(arr.shape[2])

    for node in model.nodes:
        if node["op"] == "conv2d":
            spec = node["spec"]
            kw = int(model.ref(spec["weight"]).shape[-1])
            dw = int(spec["dilation"][1])
            in_name = node["inputs"][0]
            if kw > 1:
                needed = (kw - 1) * dw + 1
                t_hist[in_name] = max(t_hist[in_name], needed)

    # Flatten weights, biases, multipliers, shifts, initial history taps, and descriptor table
    w_pool = []
    b_pool = []
    m_pool = []
    s_pool = []
    descs = []
    hist_init_entries = []
    buf_offsets = {}
    cur_buf_off = 0
    for name in tensor_names:
        buf_offsets[name] = cur_buf_off
        # Allocate [depth * C * H] bytes per tensor (index: age * C * H + c * H + h; age=0 is current frame!)
        depth = t_hist[name]
        ch, hh = t_ch[name], t_h[name]
        # Pre-populate history ages 1..depth-1 (and age 0 for input!) from real frame target_n
        arr = values[name][0]  # [C, H, T]
        for age in range(depth):
            if name != "input" and age == 0:
                continue
            src_col = arr[:, :, target_n - age]  # [C, H]
            hist_init_entries.append((cur_buf_off + age * ch * hh, src_col.reshape(-1)))
        cur_buf_off += depth * ch * hh

    for idx, node in enumerate(model.nodes):
        spec = node["spec"]
        kind = node["op"]
        out_name = node["name"]
        out_tid = tid_map[out_name]
        in0 = node["inputs"][0]
        in0_tid = tid_map[in0]
        relu = 1 if spec.get("relu", False) else 0

        if kind == "conv2d":
            w = model.ref(spec["weight"]).astype(np.int8)  # [Cout, Cin/g, kh, kw]
            b = model.ref(spec["bias"]).astype(np.int32)
            q = spec["requant"]
            m = model.ref(q["multiplier"]).astype(np.int64)
            sh = model.ref(q["shift"]).astype(np.int32)
            groups = int(spec["groups"])
            op_type = 0 if groups == 1 else 1  # 0=DENSE, 1=DWCONV
            w_off = len(w_pool); w_pool.extend(int(x) for x in w.reshape(-1))
            b_off = len(b_pool); b_pool.extend(int(x) for x in b.reshape(-1))
            m_off = len(m_pool); m_pool.extend(int(x) for x in m.reshape(-1))
            s_off = len(s_pool); s_pool.extend(int(x) for x in sh.reshape(-1))
            descs.append(dict(
                op=op_type, in0=buf_offsets[in0], in1=0, in2=0, n_in=1, out=buf_offsets[out_name],
                cin=t_ch[in0], cout=t_ch[out_name], hin=t_h[in0], hout=t_h[out_name],
                kh=int(w.shape[2]), kw=int(w.shape[3]), sh=int(spec["stride"][0]),
                ph=int(spec["padding"][0]), dh=int(spec["dilation"][0]), dw=int(spec["dilation"][1]),
                relu=relu, w_off=w_off, b_off=b_off, m_off=m_off, s_off=s_off,
                in1_h=0, in2_h=0,
            ))
        elif kind == "avg_pool2d":
            kh, kw = int(spec["kernel_size"][0]), int(spec["kernel_size"][1])
            sh_val = int(spec["stride"][0])
            q = spec["requant"]
            m_off = len(m_pool); m_pool.append(int(model.ref(q["multiplier"])))
            s_off = len(s_pool); s_pool.append(int(model.ref(q["shift"])))
            op_type = 4 if kw == 101 else 2  # 4=GAP, 2=FREQ_AVGPOOL
            descs.append(dict(
                op=op_type, in0=buf_offsets[in0], in1=0, in2=0, n_in=1, out=buf_offsets[out_name],
                cin=t_ch[in0], cout=t_ch[out_name], hin=t_h[in0], hout=t_h[out_name],
                kh=kh, kw=kw, sh=sh_val, ph=0, dh=1, dw=1,
                relu=0, w_off=0, b_off=0, m_off=m_off, s_off=s_off,
                in1_h=0, in2_h=0,
            ))
        elif kind == "add":
            ins = node["inputs"]
            shifts = [int(model.ref(q["shift"])) for q in spec["requants"]]
            common = max(shifts)
            coeffs = [int(model.ref(q["multiplier"])) << (common - s) for q, s in zip(spec["requants"], shifts)]
            m_off = len(m_pool)
            for c_val in coeffs:
                m_pool.append(int(c_val))
            s_off = len(s_pool); s_pool.append(int(common))
            descs.append(dict(
                op=3,  # 3=RESADD
                in0=buf_offsets[ins[0]],
                in1=buf_offsets[ins[1]] if len(ins) > 1 else 0,
                in2=buf_offsets[ins[2]] if len(ins) > 2 else 0,
                n_in=len(ins),
                out=buf_offsets[out_name],
                cin=t_ch[out_name], cout=t_ch[out_name], hin=t_h[out_name], hout=t_h[out_name],
                kh=t_h[ins[0]], kw=1, sh=1, ph=0, dh=1, dw=1,
                relu=relu, w_off=0, b_off=0, m_off=m_off, s_off=s_off,
                in1_h=t_h[ins[1]] if len(ins) > 1 else 0,
                in2_h=t_h[ins[2]] if len(ins) > 2 else 0,
            ))

    golden_logits = values[model.nodes[-1]["name"]][0, :, 0, target_n].astype(np.int8)
    print(f"  Generated 69-op data: act_buf={cur_buf_off}B, weights={len(w_pool)}B, golden_logits={golden_logits.tolist()}", flush=True)

    # Build initial activation buffer image (zero everywhere except history taps + frame input)
    init_act = np.zeros(cur_buf_off, dtype=np.int8)
    for off, vec in hist_init_entries:
        init_act[off:off + len(vec)] = vec

    hdr = []
    hdr.append("#pragma once")
    hdr.append("#include <stdint.h>")
    hdr.append(f"#define ACT_BUF_BYTES {cur_buf_off}")
    hdr.append(f"#define NUM_OPS {len(descs)}")
    hdr.append(f"#define FINAL_OUT_OFF {buf_offsets[model.nodes[-1]['name']]}")
    hdr.append("typedef struct {")
    hdr.append("  uint8_t op, n_in, relu, kh, kw, sh, ph, dh, dw;")
    hdr.append("  uint16_t cin, cout, hin, hout, in1_h, in2_h;")
    hdr.append("  uint32_t in0, in1, in2, out, w_off, b_off, m_off, s_off;")
    hdr.append("} kws_op_desc_t;")
    hdr.append(f"static const int8_t  G_WEIGHTS[{len(w_pool)}] = {{{c_array_i8(np.array(w_pool, dtype=np.int8))}}};")
    hdr.append(f"static const int32_t G_BIASES[{len(b_pool)}] = {{{c_array_i32(np.array(b_pool, dtype=np.int32))}}};")
    hdr.append(f"static const int64_t G_MULTS[{len(m_pool)}] = {{{c_array_i64(np.array(m_pool, dtype=np.int64))}}};")
    hdr.append(f"static const int32_t G_SHIFTS[{len(s_pool)}] = {{{c_array_i32(np.array(s_pool, dtype=np.int32))}}};")
    hdr.append(f"static const int8_t  G_INIT_ACT[{len(init_act)}] = {{{c_array_i8(init_act)}}};")
    hdr.append(f"static const int32_t G_GAP_PREV_SUM[32] = {{{c_array_i32(gap_prev_sum)}}};")
    hdr.append(f"static const int8_t  G_GAP_OLD_COL[32] = {{{c_array_i8(gap_old_col)}}};")
    hdr.append(f"static const int8_t  G_GOLDEN_LOGITS[12] = {{{c_array_i8(golden_logits)}}};")
    hdr.append("static const kws_op_desc_t G_DESCS[NUM_OPS] = {")
    for d in descs:
        hdr.append(
            f"  {{{d['op']},{d['n_in']},{d['relu']},{d['kh']},{d['kw']},{d['sh']},{d['ph']},{d['dh']},{d['dw']},"
            f"{d['cin']},{d['cout']},{d['hin']},{d['hout']},{d['in1_h']},{d['in2_h']},"
            f"{d['in0']},{d['in1']},{d['in2']},{d['out']},{d['w_off']},{d['b_off']},{d['m_off']},{d['s_off']}}},"
        )
    hdr.append("};")
    (out_dir / "kws_model_data.h").write_text("\n".join(hdr) + "\n", encoding="ascii")

    c_src = r"""#include <stdint.h>
#include "kws_model_data.h"

#define MMIO_PUTC (*(volatile uint32_t *)0x20000000u)
#define MMIO_EXIT (*(volatile uint32_t *)0x20000004u)

static int8_t  g_act[ACT_BUF_BYTES];
static int32_t g_gap_sum[32];

static inline uint32_t rd_mcycle(void) {
  uint32_t v;
  __asm__ volatile("csrr %0, mcycle" : "=r"(v));
  return v;
}

static inline uint32_t rd_minstret(void) {
  uint32_t v;
  __asm__ volatile("csrr %0, minstret" : "=r"(v));
  return v;
}

static void putc_mmio(char c) { MMIO_PUTC = (uint32_t)(uint8_t)c; }
static void puts_mmio(const char *s) { while (*s) putc_mmio(*s++); }

static void put_u32(uint32_t v) {
  char buf[12];
  int n = 0;
  if (v == 0) { putc_mmio('0'); return; }
  while (v) { buf[n++] = (char)('0' + (v % 10u)); v /= 10u; }
  while (n--) putc_mmio(buf[n]);
}

static void put_i32(int32_t v) {
  if (v < 0) { putc_mmio('-'); put_u32((uint32_t)(-v)); }
  else put_u32((uint32_t)v);
}

static inline int8_t rne64_sat8(int64_t val, int32_t shift, uint8_t relu) {
  int64_t q;
  if (shift > 0) {
    uint64_t mask = (1ULL << shift) - 1ULL;
    uint64_t rem  = ((uint64_t)val) & mask;
    uint64_t half = 1ULL << (shift - 1);
    q = val >> shift;
    if ((rem > half) || ((rem == half) && (q & 1LL))) {
      q += 1LL;
    }
  } else {
    q = val;
  }
  int64_t lo = relu ? 0LL : -128LL;
  if (q < lo) q = lo;
  if (q > 127LL) q = 127LL;
  return (int8_t)q;
}

static void run_dense_conv(const kws_op_desc_t *d) {
  const int cin = d->cin, cout = d->cout, hin = d->hin, hout = d->hout;
  const int kh = d->kh, kw = d->kw, sh = d->sh, ph = d->ph, dh = d->dh, dw = d->dw;
  const int in_frame_sz = cin * hin;
  const int8_t *w_base = &G_WEIGHTS[d->w_off];
  const int32_t *b_base = &G_BIASES[d->b_off];
  const int64_t *m_base = &G_MULTS[d->m_off];
  const int32_t *s_base = &G_SHIFTS[d->s_off];
  int8_t *out_ptr = &g_act[d->out];

  if (kh == 1 && kw == 1 && sh == 1 && ph == 0) {
    /* Fast pointwise / FC path: spatial loop outside or channel unrolled */
    for (int oc = 0; oc < cout; ++oc) {
      const int8_t *w_oc = w_base + oc * cin;
      const int32_t bias = b_base[oc];
      const int64_t mult = m_base[oc];
      const int32_t shift = s_base[oc];
      for (int oh = 0; oh < hout; ++oh) {
        int32_t acc = bias;
        for (int ic = 0; ic < cin; ++ic) {
          acc += (int32_t)g_act[d->in0 + ic * hin + oh] * (int32_t)w_oc[ic];
        }
        out_ptr[oc * hout + oh] = rne64_sat8((int64_t)acc * mult, shift, d->relu);
      }
    }
    return;
  }

  for (int oc = 0; oc < cout; ++oc) {
    const int8_t *w_oc = w_base + oc * (cin * kh * kw);
    const int32_t bias = b_base[oc];
    const int64_t mult = m_base[oc];
    const int32_t shift = s_base[oc];
    for (int oh = 0; oh < hout; ++oh) {
      int32_t acc = bias;
      for (int ic = 0; ic < cin; ++ic) {
        const int8_t *w_ic = w_oc + ic * (kh * kw);
        for (int r = 0; r < kh; ++r) {
          int ih = oh * sh + r * dh - ph;
          if ((unsigned)ih >= (unsigned)hin) continue;
          for (int c = 0; c < kw; ++c) {
            int age = (kw - 1 - c) * dw;
            int8_t xv = g_act[d->in0 + age * in_frame_sz + ic * hin + ih];
            acc += (int32_t)xv * (int32_t)w_ic[r * kw + c];
          }
        }
      }
      out_ptr[oc * hout + oh] = rne64_sat8((int64_t)acc * mult, shift, d->relu);
    }
  }
}

static void run_dw_conv(const kws_op_desc_t *d) {
  const int ch = d->cout, hin = d->hin, hout = d->hout;
  const int kh = d->kh, kw = d->kw, sh = d->sh, ph = d->ph, dh = d->dh, dw = d->dw;
  const int in_frame_sz = ch * hin;
  const int8_t *w_base = &G_WEIGHTS[d->w_off];
  const int32_t *b_base = &G_BIASES[d->b_off];
  const int64_t *m_base = &G_MULTS[d->m_off];
  const int32_t *s_base = &G_SHIFTS[d->s_off];
  int8_t *out_ptr = &g_act[d->out];

  for (int c = 0; c < ch; ++c) {
    const int8_t *w_c = w_base + c * (kh * kw);
    const int32_t bias = b_base[c];
    const int64_t mult = m_base[c];
    const int32_t shift = s_base[c];
    for (int oh = 0; oh < hout; ++oh) {
      int32_t acc = bias;
      for (int r = 0; r < kh; ++r) {
        int ih = oh * sh + r * dh - ph;
        if ((unsigned)ih >= (unsigned)hin) continue;
        for (int tw = 0; tw < kw; ++tw) {
          int age = (kw - 1 - tw) * dw;
          int8_t xv = g_act[d->in0 + age * in_frame_sz + c * hin + ih];
          acc += (int32_t)xv * (int32_t)w_c[r * kw + tw];
        }
      }
      out_ptr[c * hout + oh] = rne64_sat8((int64_t)acc * mult, shift, d->relu);
    }
  }
}

static void run_freq_avgpool(const kws_op_desc_t *d) {
  const int ch = d->cout, hin = d->hin, hout = d->hout, kh = d->kh, sh = d->sh;
  const int64_t mult = G_MULTS[d->m_off];
  const int32_t shift = G_SHIFTS[d->s_off];
  int8_t *out_ptr = &g_act[d->out];

  for (int c = 0; c < ch; ++c) {
    const int8_t *in_c = &g_act[d->in0 + c * hin];
    for (int oh = 0; oh < hout; ++oh) {
      int32_t acc = 0;
      for (int r = 0; r < kh; ++r) acc += (int32_t)in_c[oh * sh + r];
      out_ptr[c * hout + oh] = rne64_sat8((int64_t)acc * mult, shift, d->relu);
    }
  }
}

static void run_resadd(const kws_op_desc_t *d) {
  const int ch = d->cout, hout = d->hout;
  const int h0 = d->kh, h1 = d->in1_h, h2 = d->in2_h;
  const int64_t m0 = G_MULTS[d->m_off];
  const int64_t m1 = G_MULTS[d->m_off + 1];
  const int64_t m2 = (d->n_in > 2) ? G_MULTS[d->m_off + 2] : 0;
  const int32_t shift = G_SHIFTS[d->s_off];
  int8_t *out_ptr = &g_act[d->out];

  for (int c = 0; c < ch; ++c) {
    for (int oh = 0; oh < hout; ++oh) {
      int64_t acc = (int64_t)g_act[d->in0 + c * h0 + (h0 == 1 ? 0 : oh)] * m0;
      acc += (int64_t)g_act[d->in1 + c * h1 + (h1 == 1 ? 0 : oh)] * m1;
      if (d->n_in > 2) {
        acc += (int64_t)g_act[d->in2 + c * h2 + (h2 == 1 ? 0 : oh)] * m2;
      }
      out_ptr[c * hout + oh] = rne64_sat8(acc, shift, d->relu);
    }
  }
}

static void run_sliding_gap(const kws_op_desc_t *d) {
  const int64_t mult = G_MULTS[d->m_off];
  const int32_t shift = G_SHIFTS[d->s_off];
  int8_t *out_ptr = &g_act[d->out];

  for (int c = 0; c < 32; ++c) {
    int32_t s = g_gap_sum[c] + (int32_t)g_act[d->in0 + c] - (int32_t)G_GAP_OLD_COL[c];
    g_gap_sum[c] = s;
    out_ptr[c] = rne64_sat8((int64_t)s * mult, shift, d->relu);
  }
}

int main(void) {
  for (int i = 0; i < ACT_BUF_BYTES; ++i) g_act[i] = G_INIT_ACT[i];
  for (int c = 0; c < 32; ++c) g_gap_sum[c] = G_GAP_PREV_SUM[c];

  /* Enable mcycle & minstret counters (clear mcountinhibit bits 0 and 2) */
  __asm__ volatile("csrw 0x320, zero");

  uint32_t cyc_by_op[5]  = {0, 0, 0, 0, 0};
  uint32_t inst_by_op[5] = {0, 0, 0, 0, 0};

  uint32_t t_start_c = rd_mcycle();
  uint32_t t_start_i = rd_minstret();

  for (int idx = 0; idx < NUM_OPS; ++idx) {
    const kws_op_desc_t *d = &G_DESCS[idx];
    uint32_t c0 = rd_mcycle();
    uint32_t i0 = rd_minstret();
    switch (d->op) {
      case 0: run_dense_conv(d);  break;
      case 1: run_dw_conv(d);     break;
      case 2: run_freq_avgpool(d);break;
      case 3: run_resadd(d);      break;
      case 4: run_sliding_gap(d); break;
    }
    uint32_t c1 = rd_mcycle();
    uint32_t i1 = rd_minstret();
    cyc_by_op[d->op]  += (c1 - c0);
    inst_by_op[d->op] += (i1 - i0);
  }

  uint32_t t_end_c = rd_mcycle();
  uint32_t t_end_i = rd_minstret();

  int mismatches = 0;
  for (int c = 0; c < 12; ++c) {
    if (g_act[FINAL_OUT_OFF + c] != G_GOLDEN_LOGITS[c]) mismatches++;
  }

  puts_mmio("CV32E40P_BENCH total_cycles="); put_u32(t_end_c - t_start_c);
  puts_mmio(" total_instret="); put_u32(t_end_i - t_start_i);
  puts_mmio(" dense_cycles=");  put_u32(cyc_by_op[0]);
  puts_mmio(" dw_cycles=");     put_u32(cyc_by_op[1]);
  puts_mmio(" pool_cycles=");   put_u32(cyc_by_op[2]);
  puts_mmio(" add_cycles=");    put_u32(cyc_by_op[3]);
  puts_mmio(" gap_cycles=");    put_u32(cyc_by_op[4]);
  puts_mmio(" dense_inst=");    put_u32(inst_by_op[0]);
  puts_mmio(" dw_inst=");       put_u32(inst_by_op[1]);
  puts_mmio(" mismatches=");    put_u32((uint32_t)mismatches);
  puts_mmio("\nLOGITS:");
  for (int c = 0; c < 12; ++c) {
    putc_mmio(' ');
    put_i32((int32_t)g_act[FINAL_OUT_OFF + c]);
  }
  putc_mmio('\n');

  MMIO_EXIT = (uint32_t)mismatches;
  return mismatches;
}
"""
    (out_dir / "kws_sw_baseline.c").write_text(c_src, encoding="ascii")


def elf_to_word_hex(elf_path: Path, hex_path: Path, base_addr: int = 0x1C000000, mem_words: int = 32768) -> int:
    """Parse 32-bit little-endian RISC-V ELF PT_LOAD segments into full-depth Verilog $readmemh hex."""
    data = elf_path.read_bytes()
    assert data[:4] == b"\x7fELF" and data[4] == 1 and data[5] == 1, "Expected 32-bit LE ELF"
    e_phoff = struct.unpack_from("<I", data, 28)[0]
    e_phentsize, e_phnum = struct.unpack_from("<HH", data, 42)
    mem = bytearray(mem_words * 4)
    total_loaded = 0
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, _, _ = struct.unpack_from("<IIIIIIII", data, off)
        if p_type != 1 or p_filesz == 0:
            continue
        dst = p_paddr - base_addr
        assert 0 <= dst and dst + p_filesz <= len(mem), f"Segment out of SRAM bounds: 0x{p_paddr:x}"
        mem[dst:dst + p_filesz] = data[p_offset:p_offset + p_filesz]
        total_loaded += p_filesz

    words = struct.unpack(f"<{mem_words}I", mem)
    hex_path.write_text("\n".join(f"{w:08x}" for w in words) + "\n", encoding="ascii")
    return total_loaded


def main() -> None:
    t0 = time.time()
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    print("=== [1] Capturing Exact Steady-State Frame n=216 Reference (VB31) ===", flush=True)
    model = FastCausalReference(VB31_BUNDLE)
    feats = load_session0_frames(220)
    values, gap_prev_sum, gap_old_col = capture_steady_state_frame(model, feats, target_n=216)
    generate_c_benchmark(model, values, gap_prev_sum, gap_old_col, 216, BUILD_DIR)

    print("=== [2] Compiling RV32IMC (-O3) Firmware with Zig ===", flush=True)
    elf_path = BUILD_DIR / "kws_sw_baseline.elf"
    hex_path = BUILD_DIR / "kws_sw_baseline.hex"
    env = dict(**__import__("os").environ, ZIG_GLOBAL_CACHE_DIR=str(BUILD_DIR / "zigcache"))
    cmd_cc = [
        str(ZIG_EXE), "cc",
        "-target", "riscv32-freestanding-none",
        "-mcpu=generic_rv32+m+c",
        "-O3", "-ffreestanding", "-nostdlib",
        f"-I{BUILD_DIR}",
        f"-T{ROOT / 'sw/bench_cv32e40p/link.ld'}",
        str(ROOT / "sw/bench_cv32e40p/start.S"),
        str(BUILD_DIR / "kws_sw_baseline.c"),
        "-o", str(elf_path),
    ]
    proc = subprocess.run(cmd_cc, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env)
    if proc.returncode != 0:
        print(proc.stdout)
        sys.exit(proc.returncode)
    loaded_bytes = elf_to_word_hex(elf_path, hex_path)
    print(f"  Compiled ELF ({loaded_bytes} bytes loaded to SRAM hex)", flush=True)

    print("=== [3] Running on REAL CV32E40P RTL in Vivado 2021.1 XSim ===", flush=True)
    sim_dir = BUILD_DIR / "xsim"
    sim_dir.mkdir(parents=True, exist_ok=True)
    # XSim 2019.2 stalls elaborating full fpnew_pkg.sv struct functions even with FPU=0;
    # emit an exact enum-constant-only fpnew_pkg stub for integer-only (FPU=0) CV32E40P sim.
    fpnew_stub = sim_dir / "fpnew_pkg_fpu0_stub.sv"
    fpnew_stub.write_text(
        "package fpnew_pkg;\n"
        "  localparam int unsigned OP_BITS = 4;\n"
        "  typedef enum logic [OP_BITS-1:0] {\n"
        "    FMADD=0, FNMSUB=1, ADD=2, MUL=3, DIV=4, SQRT=5, SGNJ=6, MINMAX=7,\n"
        "    CMP=8, CLASSIFY=9, F2F=10, F2I=11, I2F=12, CPKAB=13, CPKCD=14\n"
        "  } operation_e;\n"
        "  localparam int unsigned FP_FORMAT_BITS = 3;\n"
        "  typedef enum logic [FP_FORMAT_BITS-1:0] {\n"
        "    FP32=0, FP64=1, FP16=2, FP8=3, FP16ALT=4\n"
        "  } fp_format_e;\n"
        "  localparam int unsigned INT_FORMAT_BITS = 2;\n"
        "  typedef enum logic [INT_FORMAT_BITS-1:0] {\n"
        "    INT8=0, INT16=1, INT32=2, INT64=3\n"
        "  } int_format_e;\n"
        "endpackage\n",
        encoding="ascii",
    )
    rtl_srcs = [str(fpnew_stub)] + [str(ROOT / f) for f in CV32E40P_RTL_FILES if not f.endswith("fpnew_pkg.sv")]
    inc_dir = str(ROOT / "soc/pulp_npu_v2/rtl/cv32e40p/rtl/include")

    for step_name, cmd in [
        ("xvlog", [str(XSIM_BIN / "xvlog.bat"), "-sv", "-i", inc_dir, *rtl_srcs]),
        ("xelab", [str(XSIM_BIN / "xelab.bat"), "-timescale", "1ns/1ps", "-debug", "off",
                   "cv32e40p_kws_bench_tb", "-s", "snap_cv32e40p_bench"]),
        ("xsim",  [str(XSIM_BIN / "xsim.bat"), "snap_cv32e40p_bench", "-runall",
                   "--onerror", "quit", "--onfinish", "quit", "--nosignalhandlers",
                   "-testplusarg", f'"HEX={hex_path.as_posix()}"']),
    ]:
        p = subprocess.run(cmd, cwd=str(sim_dir), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (sim_dir / f"{step_name}.log").write_text(p.stdout, encoding="utf-8")
        if p.returncode != 0:
            print(f"[FAIL {step_name}]")
            print(p.stdout[-3000:])
            sys.exit(p.returncode)

    sim_log = (sim_dir / "xsim.log").read_text(encoding="utf-8", errors="replace")
    m_line = re.search(r"CV32E40P_BENCH .+", sim_log)
    m_pass = re.search(r"CV32E40P_KWS_BENCH_PASS sim_cycles=(\d+)", sim_log)
    if not m_line or not m_pass:
        print("[ERROR] Missing benchmark PASS marker!")
        print(sim_log[-2500:])
        sys.exit(1)

    kv = {k: int(v) for k, v in re.findall(r"([a-z0-9_]+)=(\d+)", m_line.group(0))}
    if kv.get("mismatches", -1) != 0:
        print(f"[ERROR] Bit-exact logit mismatches={kv['mismatches']}!")
        sys.exit(1)

    # Compare directly against measured NPU T3 (SA-SDCIM + K-Prune) steady-state frame cycles
    npu_t3_avg_frame = 19420304 / 360.0  # 53,945.3 cycles/frame (from stream_summary.json)
    npu_t3_max_frame = 54636
    cpu_1frame = kv["total_cycles"]
    cpu_101frame_est = cpu_1frame * 101  # Non-streaming 101-frame full-window equivalent
    cpi = round(kv["total_cycles"] / max(1, kv["total_instret"]), 3)

    summary = {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "elapsed_s": round(time.time() - t0, 2),
        "cpu_core": "CV32E40P (RTL, RV32IMC, FPU=0, single-cycle ideal 512 KB TCDM SRAM)",
        "compiler": subprocess.check_output([str(ZIG_EXE), "version"], text=True).strip(),
        "compiler_flags": "-target riscv32-freestanding-none -mcpu=generic_rv32+m+c -O3",
        "model": "VB31/VP31 (69-op Causal BC-ResNet-1 8/8/16/16, W8A8 bit-exact)",
        "frame_tested": 216,
        "elf_loaded_bytes": loaded_bytes,
        "bit_exact_mismatches": kv["mismatches"],
        "cv32e40p_1frame_metrics": {
            "total_mcycle": cpu_1frame,
            "total_minstret": kv["total_instret"],
            "cpi": cpi,
            "breakdown_mcycle": {
                "dense_conv_pw_fc_19ops": kv["dense_cycles"],
                "dwconv_25ops": kv["dw_cycles"],
                "freq_avgpool_12ops": kv["pool_cycles"],
                "broadcast_resadd_12ops": kv["add_cycles"],
                "sliding_gap_1op": kv["gap_cycles"],
            },
            "min_clock_mhz_for_10ms_realtime": round(cpu_1frame / 1e4, 2),
            "latency_ms_at_25mhz": round(cpu_1frame / 25000.0, 3),
        },
        "npu_t3_comparison": {
            "npu_t3_avg_frame_cycles": round(npu_t3_avg_frame, 1),
            "npu_t3_max_frame_cycles": npu_t3_max_frame,
            "npu_t3_min_clock_mhz_for_10ms_realtime": round(npu_t3_max_frame / 1e4, 2),
            "npu_t3_latency_ms_at_25mhz": round(npu_t3_max_frame / 25000.0, 3),
            "same_algo_1frame_speedup_vs_cv32e40p": round(cpu_1frame / npu_t3_avg_frame, 2),
            "combined_streaming_npu_vs_101frame_window_sw_speedup": round(cpu_101frame_est / npu_t3_avg_frame, 1),
        },
    }
    (OUT_DIR / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print("\n=== CV32E40P REAL RTL BENCHMARK PASS ===", flush=True)
    print(json.dumps(summary["cv32e40p_1frame_metrics"], indent=2), flush=True)
    print(json.dumps(summary["npu_t3_comparison"], indent=2), flush=True)


if __name__ == "__main__":
    main()
