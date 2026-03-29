# stable_V1 Snapshot

## Purpose

`stable_V1` is the rollback-safe snapshot taken after:

- full `kws_top` functional verification
- single-sample system simulation: `12/12 PASS`
- multi-sample classification check: `10/10 correct`
- post-optimization synthesis refresh

This snapshot is intended to be the last known-good baseline before the
`body_engine_full` refactor from 8 permanent engines to 2 reusable engines
(`transition` / `non-transition`).

## Functional Status

- `kws_top` single-sample RTL vs Python reference: pass within tolerance
- `kws_top` 10-sample classification: 10/10 correct
- parameter source unified to `.pth`
- current top-level remains `Header -> Body(12 block) -> Classifier`

## Resource Status (xc7z020clg400-2)

- LUT: `111,803 / 53,200` (`210.2%`)
- FF: `103,361 / 106,400` (`97.1%`)
- BRAM: `135.5 / 140` (`96.8%`)
- DSP: `148 / 220` (`67.3%`)

## Known Limitation

The design is functionally correct but still does not fit because
`body_engine_full` keeps 8 `bcresblock_engine` instances permanently
instantiated. The next architecture step is to reduce this to 2 engines.

## Git / Package Policy

- git stable point: tag `stable_V1`
- development after snapshot: separate refactor branch
- manual backup: packaged under workspace root `stable_V1`

## Recovery

To return to this baseline:

```powershell
git checkout stable_V1
```

Or restore the packaged snapshot from the manual `stable_V1` backup folder.
