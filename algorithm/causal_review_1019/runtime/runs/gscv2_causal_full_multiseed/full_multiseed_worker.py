"""Use the adjacent immutable trainer and verified lossless preprocessing."""
import train_causal
from performance_preprocess import CachedNoisePreprocess, cached_dataset_class

if __name__ == '__main__':
    train_causal.Preprocess=CachedNoisePreprocess
    train_causal.IndexedSpeech=cached_dataset_class(train_causal.IndexedSpeech)
    train_causal.main()
