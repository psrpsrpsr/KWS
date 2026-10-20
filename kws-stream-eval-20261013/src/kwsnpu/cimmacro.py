"""Beat-accurate model of the reference digital SRAM compute-in-memory macro (top module ``cim_macro_top``).

The macro holds R rows of N x M weight bytes: N input lanes (two lanes form one ICP), M output columns (OC). With
row `r` selected, every REUSE beat computes for each OC

    acc[o] = sum_{l < N} W[r][l][o] * xin[l]            (int8 x int8, or uint8 x uint8 when wsignd_cfg = 0)

Timing the model reproduces (docs/design/cim_macro_contract.md lists every rule with its evidence):
- cim_en in beat b: beat b + 1 is RELOAD (the row is copied to the S1 latches, no product), beats b + 2 ..
  b + 2 + reuse_count are REUSE; xin of a REUSE beat appears on acc_out two beats later with acc_valid = 1.
- reuse_count_cfg and wsignd_cfg are sampled only in IDLE; a run is at most 256 REUSE beats.
- A global write stores one ICP of one row per beat (2 x M bytes, N / 2 beats per row). It is accepted in IDLE and
  for ICPs whose S1 copy is current; it is refused in the beat that changes the row and in RELOAD.

A beat is the interval between two rising clock edges: step(inputs) returns what the outputs show during the beat,
then advances the registers. scripts/cim_cosim.py compares this model with the reference RTL beat by beat for
(N, M, R) = (16, 2, 18), the only configuration the reference RTL accepts. Other configurations are extrapolated:
the adder tree is taken as an exact sum of 17 + ceil(log2 N) bits, and the real tree for N = 48 is unknown.
hw/macro/cim_macro_param (cimp_macro_top) is the same macro written for any (N, M, R); scripts/cimp_cosim.py
compares it with this model at several geometries.

Adder-tree nodes: the RTL adds the 16 products of an OC as 4 sums of 4 lanes (19 bits), then 2 sums of 8 lanes
(20 bits), then the sum on acc_out (21 bits). The sums over 4 and 8 lanes are internal nodes, not ports; a macro
built with taps=(4, 2) reports them from step() so that the co-simulation can compare them and mapping programs
that read a row in segments (kwsnpu.mapping, Geometry.taps) can run on the model and on the RTL.
"""
import numpy as np

IDLE, RELOAD, REUSE = 0, 1, 2
STATE_NAMES = ("IDLE", "RELOAD", "REUSE")
EPOCH = 256                                           # REUSE beats one cim_en can cover (8-bit reuse_count_cfg)
LATENCY = 2                                           # beats from xin to acc_out

INPUTS = ("cim_en", "cim_row_addr", "global_rw_en", "global_rw_mode", "global_row_addr", "global_wdata",
          "global_bwen", "MUX_SEL", "wsignd_cfg", "reuse_count_cfg", "dbg_icp_sel", "xin", "rst")


def clog2(n):
    return max(1, (n - 1).bit_length())


def bits(value, width, signed):
    """A `width`-bit pattern read as a signed or unsigned integer."""
    return value - (1 << width) if signed and value >> (width - 1) else value


class CimMacro:
    def __init__(self, N=16, M=2, R=18, ACC_W=24, taps=()):
        if N % 2:
            raise ValueError("N must be even (two lanes form one ICP)")
        if any(s < 1 or N % s for s in taps):
            raise ValueError(f"taps {tuple(taps)} do not cut {N} lanes into equal segments")
        self.N, self.M, self.R, self.ACC_W = N, M, R, ACC_W
        self.taps = tuple(taps)                          # segment counts whose sums step() reports as "nodes"
        self.ICP = N // 2
        self.row_w = clog2(R)
        self.raw_w = 17 + (N - 1).bit_length()           # adder-tree output width; 21 bits for N = 16 as in the RTL
        if self.raw_w > ACC_W:
            raise ValueError(f"raw sum of {self.raw_w} bits exceeds ACC_W={ACC_W}")
        self.s2 = None                                   # s2_register has no reset: X until first sampled
        self.reset()

    def reset(self):
        M, N, R, ICP = self.M, self.N, self.R, self.ICP
        self.state = IDLE
        self.epoch_aligned = 0
        self.epoch_row = 0
        self.reuse_counter = 0
        self.reuse_latched = 0
        self.LREAD_EN = self.GLOBAL_EN = self.GLOBAL_MODE = 0
        self.CIM_ROW_ADDR_O = self.GA_ROW_O = 0
        self.CIM_READ_EN = self.PG_SEL_VEC = 0
        self.GLOBAL_WDATA_O = self.GLOBAL_BWEN_O = self.MUX_SEL_O = 0
        self.S2_VALID = self.WSIGND = 0
        self.global_done = self.ALL_ALIGNED = self.dbg_compute_done = 0
        self.access_grant = self.pg_seen = 0
        self.conflict = [0] * ICP
        self.s2_valid_d1 = self.acc_valid = 0
        self.acc_out = [0] * M                           # ACC_W-bit patterns
        self.mem = np.zeros((M, N, R), dtype=np.int64)   # [OC][lane = 2 * icp + small][row], unsigned bytes
        self.s1 = np.zeros((M, N), dtype=np.int64)       # unsigned bytes

    # ------------------------------------------------------------ combinational
    def _decode(self, addr):
        """Global linear address -> (icp, row), following the RTL comparator chain; row truncated to row_w bits."""
        icp, row = 0, addr & ((1 << self.row_w) - 1)
        for k in range(self.ICP):
            if addr >= self.R * k:
                icp, row = k, (addr - self.R * k) & ((1 << self.row_w) - 1)
        return icp, row

    def tree_nodes(self, seg=1):
        """The adder tree's sums over each of `seg` segments of N / seg lanes, [OC][segment], as bit patterns of
        17 + ceil(log2(N / seg)) bits; None while S2 is still X. They are combinational from S2: the sums of the
        xin of beat t stand in beat t + 1, one beat before acc_out."""
        if self.s2 is None:
            return None
        v = self.s2
        if self.WSIGND:
            v = np.where(v >> 16 != 0, v - (1 << 17), v)
        n = self.N // seg
        mask = (1 << (17 + (n - 1).bit_length())) - 1
        return [[int(t) & mask for t in row] for row in v.reshape(self.M, seg, n).sum(axis=2)]

    def tree_raw(self):
        """Adder-tree output of every OC as a raw_w-bit pattern; None while S2 is still X."""
        nodes = self.tree_nodes()
        return None if nodes is None else [row[0] for row in nodes]

    def acc_values(self):
        """acc_out as integers under the current WSIGND."""
        return [bits(a, self.ACC_W, bool(self.WSIGND)) for a in self.acc_out]

    def _gread(self):
        if not (self.GLOBAL_EN and not self.GLOBAL_MODE):
            return 0, 0
        icp = max((i for i in range(self.ICP) if self.PG_SEL_VEC >> i & 1), default=0)
        sel, data = self.MUX_SEL_O, 0
        for o in range(self.M):
            for small in (0, 1):
                byte = int(self.mem[o, 2 * icp + small, self.GA_ROW_O])
                pair = (byte >> (4 + sel) & 1) << 1 | (byte >> sel & 1)
                data |= pair << (4 * o + 2 * small)
        return 1, data

    # ------------------------------------------------------------ one beat
    def step(self, cim_en=0, cim_row_addr=0, global_rw_en=0, global_rw_mode=0, global_row_addr=0, global_wdata=0,
             global_bwen=0, MUX_SEL=0, wsignd_cfg=0, reuse_count_cfg=0, dbg_icp_sel=0, xin=None, rst=0):
        M, N, ICP = self.M, self.N, self.ICP
        if rst:                                          # asynchronous reset: outputs show reset values, inputs ignored
            self.reset()
            cim_en = global_rw_en = 0
        full = (1 << ICP) - 1
        st = self.state
        ga_icp, ga_row = self._decode(global_row_addr)
        reload_entry = bool(cim_en) and st in (IDLE, REUSE)
        row_change = cim_row_addr != self.epoch_row
        if st == IDLE and not cim_en:
            eff_read = 0
        elif reload_entry and row_change:
            eff_read = full
        else:
            eff_read = ~self.epoch_aligned & full
        next_global_en = int(bool(global_rw_en) and not (eff_read >> ga_icp & 1))
        next_pg = (1 << ga_icp) if next_global_en else 0
        next_lread = int(reload_entry)
        last_beat = st == REUSE and self.reuse_counter == self.reuse_latched
        gread_valid, gread_data = self._gread()
        raw = self.tree_raw()

        out = {
            "acc_out": list(self.acc_out), "acc_valid": self.acc_valid,
            "gread_data": gread_data, "gread_valid": gread_valid,
            "compute_ready": int(st == IDLE or last_beat), "global_ready": 1,
            "dbg_compute_done": self.dbg_compute_done, "global_done": self.global_done,
            "ALL_ALIGNED": self.ALL_ALIGNED, "ERR_CODE": 0, "ERR_VALID": 0,
            "dbg_icp_epoch_aligned": self.epoch_aligned >> dbg_icp_sel & 1,
            "dbg_icp_access_grant": self.access_grant >> dbg_icp_sel & 1,
            "dbg_icp_pg_sel_seen": self.pg_seen >> dbg_icp_sel & 1,
            "dbg_icp_conflict_count": self.conflict[dbg_icp_sel],
            # internal signals, for the beat-by-beat comparison with the RTL and for waveforms
            "fsm_state": st, "epoch_aligned": self.epoch_aligned, "current_epoch_row": self.epoch_row,
            "reuse_counter": self.reuse_counter, "reuse_count_latched": self.reuse_latched,
            "LREAD_EN": self.LREAD_EN, "CIM_READ_EN": self.CIM_READ_EN, "CIM_ROW_ADDR_O": self.CIM_ROW_ADDR_O,
            "GLOBAL_EN": self.GLOBAL_EN, "GLOBAL_MODE": self.GLOBAL_MODE, "PG_SEL_VEC": self.PG_SEL_VEC,
            "GA_ROW_O": self.GA_ROW_O, "S2_VALID": self.S2_VALID, "WSIGND": self.WSIGND,
            "s1": self.s1.copy(), "s2": None if self.s2 is None else self.s2.copy(), "acc_raw": raw,
            "nodes": None if raw is None else {s: self.tree_nodes(s) for s in self.taps},
            "accepted": next_global_en,                  # model-only: this beat's global access is admitted
        }
        if rst:
            return out

        # ---------------- data plane: everything reads the register values before the edge
        mem_next, s1_next = self.mem, self.s1
        if self.GLOBAL_EN and self.GLOBAL_MODE:
            mem_next = self.mem.copy()
            for icp in range(ICP):
                if self.PG_SEL_VEC >> icp & 1:
                    for o in range(M):
                        for small in (0, 1):
                            if not (self.GLOBAL_BWEN_O >> (2 * o + small) & 1):
                                mem_next[o, 2 * icp + small, self.GA_ROW_O] = \
                                    self.GLOBAL_WDATA_O >> (16 * o + 8 * small) & 0xFF
        if self.LREAD_EN and self.CIM_READ_EN:
            s1_next = self.s1.copy()
            for icp in range(ICP):
                if self.CIM_READ_EN >> icp & 1:
                    s1_next[:, 2 * icp:2 * icp + 2] = self.mem[:, 2 * icp:2 * icp + 2, self.CIM_ROW_ADDR_O]
        s2_next = self.s2
        if self.S2_VALID:
            x = np.zeros(N, dtype=np.int64) if xin is None else np.asarray(xin, dtype=np.int64) & 0xFF
            if self.WSIGND:
                a = np.where(self.s1 > 127, self.s1 - 256, self.s1)
                b = np.where(x > 127, x - 256, x)
                s2_next = (a * b[None, :]) & 0x1FFFF
            else:
                s2_next = self.s1 * x[None, :]
        acc_next = self.acc_out
        if self.s2_valid_d1:
            acc_next = [bits(r, self.raw_w, True) & ((1 << self.ACC_W) - 1) if self.WSIGND else r for r in raw]

        # ---------------- control plane
        ea = self.epoch_aligned
        ea_next, row_next = ea, self.epoch_row
        if reload_entry and row_change:                                   # R1: a new row invalidates every S1 copy
            row_next, ea_next = cim_row_addr, 0
        if st == RELOAD:                                                  # R2: the ICPs just read are current
            ea_next |= self.CIM_READ_EN
        if self.GLOBAL_EN and self.GLOBAL_MODE and self.GA_ROW_O == self.epoch_row:   # R3: a write to the current row
            ea_next &= ~self.PG_SEL_VEC & full
        if st == IDLE:
            state_next = RELOAD if cim_en else IDLE
            counter_next, s2v_next = 0, 0
        elif st == RELOAD:
            state_next, counter_next, s2v_next = REUSE, 0, 1
        else:
            if cim_en:
                state_next, counter_next, s2v_next = RELOAD, 0, 0
            elif self.reuse_counter == self.reuse_latched:
                state_next, counter_next, s2v_next = IDLE, self.reuse_counter, 0
            else:
                state_next, counter_next, s2v_next = REUSE, self.reuse_counter + 1, 1
        if global_rw_en and not next_global_en and self.conflict[ga_icp] != 0xFF:
            self.conflict[ga_icp] += 1
        self.pg_seen = 0 if (st == IDLE and cim_en) else self.pg_seen | self.PG_SEL_VEC
        self.access_grant = self.PG_SEL_VEC
        self.dbg_compute_done = int(last_beat and not cim_en)
        self.ALL_ALIGNED = int(ea == full)
        self.global_done = self.GLOBAL_EN
        self.acc_valid, self.s2_valid_d1 = self.s2_valid_d1, self.S2_VALID
        if st == IDLE:
            self.reuse_latched, self.WSIGND = reuse_count_cfg & 0xFF, int(bool(wsignd_cfg))
        self.LREAD_EN = next_lread
        self.CIM_READ_EN = eff_read if next_lread else 0
        self.GLOBAL_EN, self.PG_SEL_VEC, self.GLOBAL_MODE = next_global_en, next_pg, int(bool(global_rw_mode))
        self.CIM_ROW_ADDR_O, self.GA_ROW_O = cim_row_addr, ga_row
        self.GLOBAL_WDATA_O, self.GLOBAL_BWEN_O, self.MUX_SEL_O = global_wdata, global_bwen, MUX_SEL
        self.S2_VALID = s2v_next
        self.state, self.reuse_counter = state_next, counter_next
        self.epoch_aligned, self.epoch_row = ea_next, row_next
        self.mem, self.s1, self.s2, self.acc_out = mem_next, s1_next, s2_next, acc_next
        return out


# ---------------------------------------------------------------- stimulus helpers

def stim(**ports):
    """Inputs of one beat; ports not given are 0. xin is N bytes, lane 0 first."""
    s = dict.fromkeys(INPUTS, 0)
    s["xin"] = None
    s.update(ports)
    return s


def gwrite(R, M, icp, row, pairs, **ports):
    """One global-write beat: ICP `icp` of row `row`; pairs[oc] = (byte of lane 2 * icp, byte of lane 2 * icp + 1)."""
    if len(pairs) != M:
        raise ValueError(f"{len(pairs)} byte pairs for M={M}")
    data = sum(((int(b1) & 0xFF) << 8 | (int(b0) & 0xFF)) << (16 * o) for o, (b0, b1) in enumerate(pairs))
    return stim(global_rw_en=1, global_rw_mode=1, global_row_addr=icp * R + row, global_wdata=data, **ports)


def row_write(R, row, image, **ports):
    """The N / 2 global-write beats that store image[N, M] (lane, OC) in row `row`."""
    image = np.asarray(image)
    N, M = image.shape
    return [gwrite(R, M, icp, row, [(image[2 * icp, o], image[2 * icp + 1, o]) for o in range(M)], **ports)
            for icp in range(N // 2)]
