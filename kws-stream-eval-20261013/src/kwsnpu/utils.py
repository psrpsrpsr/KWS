"""Small helpers shared by the model and NPU analysis."""
import math


def ceil_div(a: int, b: int) -> int:
    """Integer ceiling of a / b for positive b."""
    if b <= 0:
        raise ValueError("b must be positive")
    return -(-a // b)


def conv_out_dim(size: int, kernel: int, stride: int, padding: str) -> int:
    """Output length along one axis for 'same' or 'valid' padding (TensorFlow convention)."""
    if padding == "same":
        return ceil_div(size, stride)
    if padding == "valid":
        if kernel > size:
            raise ValueError("kernel larger than input with valid padding")
        return (size - kernel) // stride + 1
    raise ValueError(f"unknown padding {padding!r}")


def same_pad_total(size: int, kernel: int, stride: int) -> int:
    """Total padding (both sides) that TensorFlow 'same' padding adds along one axis."""
    out = ceil_div(size, stride)
    return max((out - 1) * stride + kernel - size, 0)


def tensor_bytes(shape, dtype_bytes: int = 1) -> int:
    """Storage of a dense tensor in bytes."""
    return math.prod(shape) * dtype_bytes


def fmt_si(value: float, unit: str = "") -> str:
    """Format with k/M/G suffix and three significant figures, e.g. 2656768 -> '2.66M'."""
    value = float(f"{value:.3g}")  # round first so 999999 -> 1e6 picks 'M', not '1e+03k'
    for factor, suffix in ((1e9, "G"), (1e6, "M"), (1e3, "k")):
        if abs(value) >= factor:
            return f"{value / factor:.3g}{suffix}{unit}"
    return f"{value:.3g}{unit}"
