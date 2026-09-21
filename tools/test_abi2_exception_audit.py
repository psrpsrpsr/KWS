"""Synthetic host-audit mutation checks, not DUT coverage."""
import copy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"scripts"))
from audit_abi2_exception import dma_matrix

def fixture(kind):
    rows=[];stages=[];logs=[]
    if kind==10:
        for w in (0,1,2):
            for f in (0,1):
                for r in (0,2):
                    checks=(108 if w==0 else 106)-(45 if f else 0)
                    rows.append(dict(window=w,first_resp=f,late_resp=r,checks=checks))
                    stages.append(dict(stage=f"run_{w}_{f}_{r}",log="synthetic"))
                    logs.append(f"D10_UNIT_PASS window={w} first={f} late_resp={r} checks={checks} terminal=1")
    elif kind==11:
        for m in range(6):
            for f in (0,1):
                if m<2 and f:continue
                rows.append(dict(mode=m,first_resp=f,checks=1))
                stages.append(dict(stage=f"run_{m}_{f}",log="synthetic"))
                logs.append(f"D11_UNIT_PASS mode={m} first={f} checks=1 terminal=1")
    else:
        for s in (0,1):
            for r in (0,2):
                for w in range(5):
                    for f in (0,1):
                        if w==4 and r:continue
                        rows.append(dict(split=s,late_resp=r,window=w,first=f,checks=1))
                        stages.append(dict(stage=f"run_{s}_{r}_{w}_{f}",log="synthetic"))
                        logs.append(f"D12_UNIT_PASS split={s} late_resp={r} window={w} first={f} checks=1 terminal=2")
    return dict(runs=rows,stages=stages),"\n".join(logs)

class ExceptionAuditTests(unittest.TestCase):
    def test_complete_matrices(self):
        for k in (10,11,12):
            r,log=fixture(k)
            with patch.object(Path,"read_text",return_value=log):dma_matrix(r)
    def test_duplicate_cannot_replace_missing_row(self):
        for k in (10,11,12):
            r,log=fixture(k);r["runs"][-1]=copy.deepcopy(r["runs"][0])
            with patch.object(Path,"read_text",return_value=log),self.assertRaises(AssertionError):dma_matrix(r)
    def test_missing_or_duplicate_raw_marker(self):
        for k in (10,11,12):
            r,log=fixture(k);first=log.splitlines()[0]
            for corrupted in (log.replace(first,""),log+"\n"+first):
                with patch.object(Path,"read_text",return_value=corrupted),self.assertRaises(AssertionError):dma_matrix(r)
    def test_wrong_check_count(self):
        for k in (10,11,12):
            r,log=fixture(k);r["runs"][0]["checks"]+=1
            with patch.object(Path,"read_text",return_value=log),self.assertRaises(AssertionError):dma_matrix(r)
if __name__=="__main__":unittest.main()
