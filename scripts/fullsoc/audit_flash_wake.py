"""Audit a completed F1-F3/P1-P4/Flash-P2 matrix against its pinned inputs."""
import argparse
import hashlib
import json
import re
from pathlib import Path

from check_uart_csv import HEADER, verify
from summarize_coverage import native_hits, observed_hits

CASES = ("F1","F2","F3","P1","P2","P3","P4","Flash_P2")


def read_octets(path):
    tokens=path.read_text(encoding="ascii").split()
    if not tokens or any(not re.fullmatch(r"[0-9A-Fa-f]{2}",t) for t in tokens):
        raise ValueError("invalid byte dump: "+str(path))
    return bytes.fromhex("".join(tokens))


def require(condition, message):
    if not condition:
        raise ValueError(message)


def audit(case, root, reference):
    report=json.loads((root/"report.json").read_text())
    text=(root/"run.log").read_text(errors="replace")
    corrected_parser=report.get("error")=="non-hexadecimal number found in fromhex() arg at position 2"
    commands={cmd["log"]:cmd for cmd in report["commands"]}
    if corrected_parser:
        require(case in ("P2","P3","Flash_P2") and commands["run.log"]["returncode"]==0
                and report["acceptance"]["passed"] and commands["run.log"]["log_sha256"]==
                hashlib.sha256((root/"run.log").read_bytes()).hexdigest(),"original simulation authenticity")
    else:
        require(report.get("passed"),"simulator/runner: "+str(report.get("error")))
    for key in ("frozen_source_unchanged","production_source_unchanged","validation_inputs_unchanged",
                "frozen_fixture_unchanged","original_fixture_unchanged","execution_inputs_unchanged",
                "compile_dependencies_unchanged"):
        require(report.get(key) is True,key)
    opts=report["arguments"]
    flash=case.startswith("F")
    require(bool(opts["flash"])==flash,"wrong boot mode")
    expected_pattern=int(case[-1]) if "P" in case else None
    require(opts.get("wake_pattern")==expected_pattern,"wrong wake pattern")
    require(report["per_gating_enabled"]==bool(expected_pattern),"wrong PER configuration")
    hits=observed_hits(text)
    cover_file=root/("offline_ucdb.log" if corrected_parser else "ucdb_report.log")
    require(native_hits(cover_file.read_text())==hits,"functional coverage logs vs UCDB")
    passes=re.findall(r"FULLSOC_STREAM_CPU_PASS stage=5 records=(\d+) samples=(\d+) serial_slots=(\d+)",text)
    irq=re.findall(r"FULLSOC_IRQ_PASS ack=(\d+) handlers=(\d+) wfi=(\d+) sleeping_cycles=(\d+) result_irqs=(\d+) terminal_irqs=(\d+)",text)
    boots=2 if case=="F3" else 1
    require(len(passes)==len(irq)==boots,"unmatched CPU/IRQ boot markers")
    row={"records":[int(p[0]) for p in passes],"samples":[int(p[1]) for p in passes],
         "irq":[int(p[4]) for p in irq],"slots":[int(p[2]) for p in passes],"coverage":hits}
    row["corrected_offline_parser"]=corrected_parser
    row["ucdb_sha256"]=hashlib.sha256((root/"run.ucdb").read_bytes()).hexdigest()
    native=cover_file.read_text()
    if expected_pattern:
        terms=("flash_uart","cpu_closed","manager_closed","stop_reclose","second_wake","closing_ack")
        group=re.search(r"(?ms)^\s*Covergroup instance flash_per_observed[^\n]*\n(.*?)(?=^\s*Covergroup (?:instance|type)|\Z)",native)
        require(group,"missing dedicated native coverage")
        counts={}
        for name in terms:
            match=re.search(r"(?m)^\s*bin "+name+r"\s+(\d+)\b",group[1])
            require(match,"missing native bin "+name)
            counts[name]=int(match[1])
            require(counts[name]==len(re.findall(r"(?m)^# FLASH_PER_COV "+name+r" t=",text)),"UCDB/log mismatch: "+name)
        needed={1:["cpu_closed"],2:["manager_closed","stop_reclose"],3:["manager_closed","stop_reclose","second_wake"],4:["cpu_closed","closing_ack"]}[expected_pattern]
        if flash: needed+=["flash_uart"]
        require(all(counts[k] for k in needed),"unhit planned bin")
        row["flash_per_bins"]=counts
    if flash:
        entries=re.findall(r"FLASH_KWS_ENTRY bytes=(\d+) spi_reads=(\d+)",text)
        image=read_octets(root/"flash.hex")
        require(hashlib.sha256(image).hexdigest()==report["flash"]["sha256"],"Flash image hash")
        require(len(entries)==boots and all(int(b)==report["flash"]["payload_bytes"] for b,_ in entries),
                "application entry before complete load")
        counts=[int(n) for _,n in entries]
        row["spi_reads"]=[n-p for p,n in zip([0]+counts,counts)]
        require(min(row["spi_reads"])>0,"missing SPI reload")
        row["loaded_bytes"]=int(entries[0][0])
        sram=re.findall(r"FLASH_SRAM_VERIFIED bytes=(\d+) t=\s*(\d+)ns",text)
        require(len(sram)==boots and all(int(n)==row["loaded_bytes"] for n,_ in sram),"physical SRAM byte count")
        row["entry_ns"]=[int(t) for _,t in sram]
        row["fe_frames"]=[int(n) for n in re.findall(r"FLASH_FE_FRAMES maximum=(\d+)",text)]
        require(len(row["fe_frames"])==boots,"missing FE frame telemetry")
    if case in ("F1","F2","F3"):
        short=case!="F2"
        require(row["fe_frames"]==[124 if short else 299]*boots,"emitted FE frame count")
        require(row["records"]==[24 if short else 199]*boots,"record count")
        require(row["samples"]==[20000 if short else 48000]*boots,"PCM count")
        require(row["irq"]==[3 if short else 20]*boots,"result IRQ count")
        require(hits["IRQ_TAIL"]==boots and hits["BATCH_TEN"]==(2 if short else 19)*boots,
                "batch/tail distribution")
        row["uart"]=verify(root/"uart_rx.hex",root/"fixture/pcm_fixture/logits.mem",text,1,boots)
        if case=="F2":
            require(read_octets(root/"uart_rx.hex")==read_octets(reference),
                    "F2 TX differs from fastboot baseline")
    else:
        wakes=re.findall(r"UART_WAKE_PASS pattern=P(\d+) reads=(\d+) commits=(\d+) closing=(\d+) wakes=(\d+) recloses=(\d+)",text)
        require(len(wakes)==1 and int(wakes[0][0])==expected_pattern,"missing wake witness")
        row["wake"]=[int(v) for v in wakes[0][1:]]
        if expected_pattern==4:
            row["fresh_ack_reads"]=int(re.search(r"UART_FRESH_ACK_COLLISIONS (\d+)",text)[1])
            require(row["fresh_ack_reads"]>0,"no causal CLOSING-to-ACK proof")
        if expected_pattern in (2,3):
            expected=[]
            scores=read_octets(root/"fixture/pcm_fixture/logits.mem")
            for first in ([0,20] if expected_pattern==3 else [0]):
                expected.extend([b"BEGIN,1,1",HEADER])
                for i in range(first,first+10):
                    vals=[b if b<128 else b-256 for b in scores[12*i:12*i+12]]
                    expected.append(",".join(map(str,[100+i,1]+vals)).encode())
            raw=read_octets(root/"uart_rx.hex")
            require(raw==b"".join(x+b"\r\n" for x in expected),"UART pad vs golden")
            row["uart_bytes"]=len(raw)
            row["closures_ns"]=re.findall(r"UART_ROOT_CLOSED last_stop=\s*(\d+)ns closed=\s*(\d+)ns",text)
            row["leaf_ns"]=re.findall(r"UART_LEAF_RELEASE stop_end=\s*(\d+)ns last_leaf=\s*(\d+)ns ack_off=\s*(\d+)ns",text)
            require(len(row["leaf_ns"])==len(row["closures_ns"])==expected_pattern-1,"stop/leaf/root witness count")
    return row


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--reference-tx",type=Path,required=True)
    ap.add_argument("--output",type=Path,required=True)
    ap.add_argument("cases",nargs="+",help="CASE=run_directory")
    args=ap.parse_args()
    cases=dict(arg.split("=",1) for arg in args.cases)
    require(set(cases)==set(CASES),"incomplete matrix")
    results={}
    for case in CASES:
        try:
            results[case]=dict(passed=True,**audit(case,Path(cases[case]),args.reference_tx))
        except (ValueError,KeyError,OSError) as exc:
            results[case]={"passed":False,"error":str(exc)}
    args.output.write_text(json.dumps(results,indent=2)+"\n")
    return int(any(not row["passed"] for row in results.values()))

if __name__=="__main__":
    raise SystemExit(main())
