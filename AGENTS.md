# KWS repository handoff

## Start here

- Read `docs/versioning/CHANGELOG.md` and inspect `git status` before editing.
- Current RTL baseline: `docs/architecture/kws_v3_str1_architecture.md`.
- Production directory map: `docs/architecture/kws_rtl_layout_r1.md`.
- Causal migration plan: `docs/plans/kws_causal_rtl_migration_v1.md`.
- Recovery/version workflow: `docs/versioning/README.md`.
- Remote publication workflow: `docs/versioning/REMOTE_PUBLISH.md`.

## Default remote destination

The user selected `https://github.com/CIM-Arch-Lab/NebulaCore.git`, branch
`feature/nc-a0-abi2-w8a8-e2e`, as the default destination when asking to
commit/push to the remote repository. `origin` refers to this repository;
`legacy-npu` retains the previous NPU remote for reference.
In NebulaCore, this project's root is `targets/nc_a0_single_macro/`.
Resolve the paths in this file relative to that project root. Preserve the
other NebulaCore targets and its existing history; never force-push to replace
the repository with the standalone project. Follow REMOTE_PUBLISH.md to map
the standalone source into the target and preserve source commits/tags.
The destination preference does not authorize unsolicited future pushes.

The causal plan is not implemented merely because the document exists. Continue
from the first incomplete stage within the user's requested scope. Production
RTL is in `rtl/kws/`; `rtl/v1/` contains legacy finite/A24 code only; copies below `algorithm/**/project/` are research
delivery snapshots, not the current hardware implementation.

## Preserve iteration history

- Keep old commits/tags and `releases/<version>/` immutable. Use a new version for
  changed model assets, schedule, numerical ABI or acceptance evidence.
- For each completed code iteration, update architecture/plan state and add a
  record under `docs/versioning/versions/` plus a CHANGELOG entry. Record actual
  checks and limitations, then commit the relevant code, tests, docs and assets
  unless the user explicitly asks to leave changes uncommitted.
- Never claim that a historical report proves newly modified RTL. Bind evidence
  to source/model/fixture hashes and preserve failed runs.
- `build/` is disposable. Preserve required ignored assets in a versioned release
  before cleanup. Use a separate checkout for restoration; do not reset or clean
  away uncommitted user work.
- Do not push to a remote unless the user has authorized it. Local versioning
  does not require repeated confirmation when already requested.

## Numeric and streaming contracts

Distinguish continuous sliding-window inference from finite-utterance flushing,
lookahead from history warmup, fake quantization from ABI2 integer execution,
and functional RTL evidence from physical timing/power signoff. Preserve valid/
ready, generation ownership, residual scale alignment, signed RNE and saturation
ordering. Generate ABI bindings from their schema; do not hand-edit duplicates.
