# Legacy RTL and diagnostic entrypoints

Current production KWS V3 RTL is in [`../kws/`](../kws/).
This directory retains finite-utterance/A24/legacy infrastructure and its
diagnostic filelists. Shared ABI2 and frontend modules have moved to `rtl/kws/`;
the legacy filelists reference their canonical locations instead of copies.
Do not use this directory name to identify the current product release.
Restore old releases through their original Git tags and immutable release assets.
