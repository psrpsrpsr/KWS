"""Pure log evidence predicate for write-abort scenarios."""
import re

def evidence(log,case):
    if case not in ("aw","w","split"): return False
    writes=3 if case=="split" else 4
    rows=re.findall(r"jobs=(\d+) accepted=(\d+) expected=(\d+) actual=(\d+) matched=(\d+) input_beats=(\d+) output_beats=(\d+) b=(\d+) core_before_b=(\d+) early_status_checks=(\d+) start_stall_reads=(\d+) macro_compute=(\d+) csr=(\d+)",log)
    if len(rows)!=1: return False
    v=list(map(int,rows[0]))
    return (v[:5]==[2]*5 and v[5:8]==[1010,writes,3] and v[8]>=1 and v[9]>=2
        and v[10]>0 and v[11]==33334 and v[12]>27900
        and log.count(f"ABI2_WRITE_ABORT_HELD mode={case} ABORT=OKAY START=SLVERR W=0 owner=1")==1
        and log.count(f"ABI2_WRITE_ABORT_RECOVERY mode={case} accepted=2 aborted=1 successful=1 matched=2 R=1010 W={writes} B=3 publishes=1 commits=1")==1)
