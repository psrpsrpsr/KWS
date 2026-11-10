# STR1 batch IRQ R1 evidence

`evidence.zip`: 1545 files, 5807260 bytes.
SHA-256: `c4d4835b938f2ae155ef1b37544bf499a4e265945913a3e7643d5441f415983a`.

`manifest.json` authenticates each archive entry. `summary.json` preserves the
four complete SoC reports; `verification.txt` records local size/SHA/CRC checks.
The archive includes exact source/firmware/fixture snapshots, unit/clock tests,
raw simulation logs and unsuccessful static CDC reports. No simulator libraries.

See [version record](../../docs/versioning/versions/kws-fullsoc-batch-irq-r1-20261110.md)
and [run guide](../../scripts/fullsoc/README.md). Restore into an isolated checkout,
recover `build/fullsoc_real_vb31_20261108/` from the archive, supply the installed
RISC-V GCC path and submit a new LSF output name. Commands are in report.json
and submission files; replace the original absolute Linux root.

This release passes the named digital functionality tests, not static CDC/RDC
or physical signoff. Static FIFO findings remain explicitly open. Git newline
normalization can differ from simulation bytes; use archive snapshots for hashes.
