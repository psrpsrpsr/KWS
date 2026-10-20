"""Read-only audit of the external fixed-frontend candidate; outputs stay local."""
import hashlib
import json
import os
from pathlib import Path
import sys
import time
import unittest
from datetime import datetime

ROOT = Path(__file__).resolve().parents[1]
TRAIN = Path(r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main")
OUT = ROOT / "build" / ("frontend-review-" + datetime.now().strftime("%Y%m%d-%H%M%S"))
OUT.mkdir(parents=True)
sys.path.insert(0, str(TRAIN))
os.environ["OMP_NUM_THREADS"] = "2"
os.environ["MKL_NUM_THREADS"] = "2"
import torch
import soundfile as sf
import numpy as np

torch.set_num_threads(2)
from hw_qat.data import DeterministicSpeechCommands, LogMelFrontend
from hw_qat.integer_frontend import FixedPointLogMelFrontend, float_waveform_to_pcm16
from hw_qat.evaluate_integer import load_and_compile_integer, evaluate_integer
from hw_qat.export_e2e import load_e2e_summary

def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()

def dump(name, obj):
    (OUT / name).write_text(json.dumps(obj, indent=2, ensure_ascii=False, default=str)+"\n", encoding="utf-8")

print(f"OUT={OUT}", flush=True)
report = {"started": datetime.now().isoformat(), "command": sys.argv,
          "torch": torch.__version__, "threads": 2, "passed": False}
try:
    ck = TRAIN / "checkpoints/hw_qat_e2e_w8a8/deploy_best.pth"
    source = TRAIN / "bcresnet_v1_tau1.0_best_1118.pth"
    watched = [ck, source, *sorted((TRAIN / "hw_qat").glob("*.py")),
               *sorted((TRAIN / "tests").glob("test*frontend*.py")),
               TRAIN / "tests/test_export_e2e.py", Path(__file__)]
    before = {str(p): sha(p) for p in watched}
    report["source_hashes"] = before
    summary = load_e2e_summary(TRAIN / "artifacts/bcresnet_e2e_w8a8_v1", verify_bundles=True)
    assert sha(ck) == summary["checkpoint"]["sha256"]
    assert sha(ck) == sha(ck.with_name("last.pth"))
    report["bundle_bindings"] = summary["bundle_bindings"]
    raw = torch.load(ck, map_location="cpu", weights_only=False)
    report["checkpoint_keys"] = list(raw)
    for k in ("phase", "phase_index", "epoch_in_phase", "global_epoch", "config", "metrics"):
        if k in raw: report[k] = raw[k]
    dump("checkpoint_audit.json", report)
    print("PASS bundle hashes and checkpoint binding", flush=True)
    suite = unittest.TestSuite()
    for pattern in ("test_integer_frontend.py", "test_export_frontend.py", "test_fixed_frontend_training_eval.py", "test_export_e2e.py"):
        suite.addTests(unittest.TestLoader().discover(str(TRAIN / "tests"), pattern=pattern))
    with (OUT / "unit_tests.log").open("w", encoding="utf-8") as log:
        result = unittest.TextTestRunner(stream=log, verbosity=2).run(suite)
    report["unit_tests"] = {"run": result.testsRun, "failures": len(result.failures),
                            "errors": len(result.errors), "skipped": len(result.skipped)}
    print("UNIT", report["unit_tests"], flush=True)
    if not result.wasSuccessful(): raise RuntimeError("frontend unit tests failed")
    compiled, model = load_and_compile_integer(ck, source)
    scale = float(compiled.input_quant.scale)
    frontend = FixedPointLogMelFrontend(scale).eval()
    mel = frontend.mel_q15
    report["arithmetic"] = {"input_scale": scale, "mel_nonzero": int((mel != 0).sum()),
        "mel_nonzero_max_per_bin": int((mel != 0).sum(1).max()),
        "mel_nonzero_per_band": (mel != 0).sum(0).tolist(),
        "epsilon_q45": int(frontend.epsilon_mel_q45), "ln2_q20": int(frontend.ln2_q20),
        "denom_q20": int(frontend.mel_log_denominator_q20),
        "M": int(frontend.output_multiplier), "S": int(frontend.output_shift)}
    dataset = DeterministicSpeechCommands(TRAIN / "data/speech_commands_test_set_v0.01", seed=0, version=1)
    manifest = [{**x, "sha256": sha(x["path"])} for x in dataset.manifest()]
    dump("dataset_manifest.json", manifest)
    report["dataset_manifest_sha256"] = sha(OUT / "dataset_manifest.json")
    # Float loading is only an exact PCM16 transport adapter, not frontend arithmetic.
    outputs = []; all_labels = []; counts = {"max_input_code_difference": 0, "equal_input_codes": 0,
        "total_input_codes": 0, "fixed_saturation_codes": 0}
    float_frontend = LogMelFrontend().eval()
    tick = time.monotonic()
    def batches():
        for start in range(0, len(dataset), 32):
            waves = []
            for f in dataset.paths[start:start+32]:
                x, sr = sf.read(f, dtype="float32", always_2d=True)
                assert sr == 16000
                x = torch.from_numpy(np.ascontiguousarray(x.T)).mean(0, keepdim=True)
                if x.shape[-1] < 16000: x = torch.nn.functional.pad(x, (0,16000-x.shape[-1]))
                waves.append(x[..., :16000])
            waveform = torch.stack(waves)
            with torch.inference_mode():
                capture = frontend.forward_with_intermediates(float_waveform_to_pcm16(waveform))
                q = capture["network_input_int8"]
                qfloat = compiled.quantize_input(float_frontend(waveform))
                diff = (q.to(torch.int16)-qfloat.to(torch.int16)).abs()
                counts["max_input_code_difference"] = max(counts["max_input_code_difference"], int(diff.max()))
                counts["equal_input_codes"] += int((diff == 0).sum())
                counts["total_input_codes"] += diff.numel()
                counts["fixed_saturation_codes"] += int(((q == -128) | (q == 127)).sum())
                for k in ("fft_real_int32", "fft_imag_int32", "power_int64", "mel_acc_q15_int64", "log_mel_q20"):
                    bound = counts.setdefault(k, {"min": 0, "max": 0})
                    bound["min"] = min(bound["min"], int(capture[k].min()))
                    bound["max"] = max(bound["max"], int(capture[k].max()))
                # Save per-sample results as a second direct numeric witness.
                logits = compiled.run_int8(q)
                outputs.extend(logits.tolist())
                labels = dataset.labels[start:start+32]
                all_labels.extend(labels)
            if start % 256 == 0: print(f"EVAL {start}/{len(dataset)} elapsed={time.monotonic()-tick:.1f}s", flush=True)
            yield q, torch.tensor(labels)
    metrics = evaluate_integer(compiled, batches(), frontend=None, frontend_mode="fixed", device="cpu", fake_qat_model=model)
    report["evaluation"] = metrics
    report["frontend_observed_ranges"] = counts
    report["eval_seconds"] = time.monotonic()-tick
    dump("evaluation.json", metrics)
    dump("per_sample.json", [{"index":i,"label":label,"logits":logits,"prediction":int(np.argmax(logits))}
         for i,(label,logits) in enumerate(zip(all_labels,outputs))])
    historical = json.loads((ck.parent / "deploy_integer_test_metrics.json").read_text())
    report["matches_historical_integer"] = all(metrics[k] == historical[k] for k in ("num_samples", "num_correct", "confusion_matrix"))
    report["inputs_unchanged"] = all(sha(p)==h for p,h in before.items())
    report["passed"] = report["matches_historical_integer"] and report["inputs_unchanged"] and metrics["num_samples"] == 3081
    print("FINAL", metrics["num_correct"], metrics["num_samples"], report["passed"], flush=True)
except Exception as exc:
    report["error"] = repr(exc)
    import traceback
    traceback.print_exc()
finally:
    report["finished"] = datetime.now().isoformat()
    dump("report.json", report)
    print(f"REPORT={OUT/'report.json'}", flush=True)
sys.exit(0 if report["passed"] else 1)
