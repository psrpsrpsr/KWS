"""Preserve upstream math and RNG; cache device noise and batch-copy labels to CPU."""
from utils import Preprocess
import ctypes
import torch


def available_memory():
    class Memory(ctypes.Structure):
        _fields_ = [('length',ctypes.c_ulong),('load',ctypes.c_ulong)] + [
            (name,ctypes.c_ulonglong) for name in ('total','available','page_total','page_available',
                                                 'virtual_total','virtual_available','extended')]
    memory = Memory()
    memory.length = ctypes.sizeof(memory)
    if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(memory)):
        raise OSError('GlobalMemoryStatusEx failed')
    return memory.available


class CachedNoisePreprocess(Preprocess):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.background_noise = [v.to(self.device) for v in self.background_noise]

    def __call__(self, x, labels, **kwargs):
        return super().__call__(x, labels.cpu(), **kwargs)


def cached_dataset_class(base):
    class CachedSpeech(base):
        def __init__(self, *args, cache_samples=None, **kwargs):
            super().__init__(*args, **kwargs)
            if cache_samples is not None:
                self.rows = self.rows[:cache_samples]
            needed = len(self.rows)*16000*2
            self.cache = None
            if available_memory() < needed + 1024**3:
                print('Audio cache skipped: preserve 1 GiB free RAM', flush=True)
                return
            self.cache = []
            for i in range(len(self.rows)):
                waveform, label = super(CachedSpeech,self).__getitem__(i)
                packed = (waveform*32768).to(torch.int16)
                # Cache is lossless PCM storage, NOT model/input quantization.
                if not torch.equal(packed.float()/32768, waveform):
                    raise ValueError('Audio is not losslessly representable as PCM16')
                self.cache.append((packed,label))
            print(f'Cached {len(self.rows)} waveforms losslessly (~{needed/1024**3:.2f} GiB)', flush=True)

        def __getitem__(self, index):
            # DataLoader collates into a new tensor; augmentation never mutates cache.
            if self.cache is None:
                return super().__getitem__(index)
            packed, label = self.cache[index]
            return packed.float()/32768, label
    return CachedSpeech


if __name__ == '__main__':
    print({'available_GiB': available_memory()/1024**3})
