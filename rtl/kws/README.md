# KWS production RTL

This stable directory contains the current V3 implementation. Product releases
are identified by Git tags, model identities and version records, not folder suffixes.

| Directory | Responsibility |
| --- | --- |
| `compute/` | Shared ABI2 compute engines, numerical runtime and model memory |
| `stream/` | Causal streaming controller, state storage and NPU/PCM tops |
| `frontend/` | Continuous PCM frontend, shared FFT/Mel/log arithmetic and tables |
| `control/` | AXI-Lite adapter and KWS CSR |
| `soc/` | SoC top, STR1 sessions, I2S CDC, resource and result transport |

Production SoC filelist: `rtl/kws/soc/files.f` (run from project root).
The `abi2_` module prefix is the numerical/interface ABI, not product V2.
Legacy finite/A24 logic remains in `rtl/v1/` and can use these shared engines.
Existing benches remain in `tb/v1/`; generated ABI/model schedules remain in `generated/`.

See [layout and build guide](../../docs/architecture/kws_rtl_layout_r1.md).
