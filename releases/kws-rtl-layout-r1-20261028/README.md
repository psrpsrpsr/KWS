# RTL layout R1 evidence

Product V3, directory-only iteration dated 2026-10-28.
`evidence.zip` contains 1828 archived files with SHA-256 identities in `manifest.json`.
It includes successful and failed attempts, immutable RTL/fixture snapshots,
software logs and the known full-SoC fpnew elaboration failure.

Extract only into an empty recovery directory:

```powershell
python -m zipfile -e evidence.zip E:/your-empty-recovery-directory
```

Members retain project-relative `build/...` paths. Simulator installations and
compiled XSim databases/executables/waveforms are excluded; rerun the recorded
commands with paths rebased to your checkout. Earlier V3 model assets and the
original SoC manifest input still use the recovery packages documented in
`releases/kws-v3-20261028/README.md`; this is an evidence archive, not a replacement
for all model release archives.

See `docs/architecture/kws_rtl_layout_r1.md` for current production entrypoints and
`docs/versioning/versions/kws-rtl-layout-r1-20261028.md` for exact acceptance limits.
