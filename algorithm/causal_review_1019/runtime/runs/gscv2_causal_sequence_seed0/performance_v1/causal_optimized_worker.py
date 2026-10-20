"""Run immutable training snapshot with verified equivalent preprocessing."""
import os
from pathlib import Path
import sys

SNAPSHOT = Path('E:/bcresnet_runtime/runs/gscv2_causal_sequence_seed0')
sys.path.insert(0, str(SNAPSHOT))
sys.path.insert(0, os.environ['BCRESNET_SOURCE_ROOT'])
import train_causal
from performance_preprocess import CachedNoisePreprocess, cached_dataset_class

if __name__ == '__main__':
    train_causal.Preprocess = CachedNoisePreprocess
    train_causal.IndexedSpeech = cached_dataset_class(train_causal.IndexedSpeech)
    train_causal.main()
