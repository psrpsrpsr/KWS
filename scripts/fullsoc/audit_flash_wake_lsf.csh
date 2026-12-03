#!/bin/csh -f
# Re-run coverage extraction on immutable simulator outputs with the site tools.
set root="$1"
set flash="$2"
set wake="$3"
set golden_tx="$4"
source /apps/EDAs/cshrc/cshrc_mentor2023p
setenv MTI_VCO_MODE 64
setenv PYTHONPATH "$root/$wake/scripts/fullsoc"
cd "$root"
foreach pattern (P2 P3 Flash_P2)
    set output="$root/$wake/build/$pattern"
    if ( ! -f "$output/run.ucdb" ) exit 2
    vcover report -details "$output/run.ucdb" > "$output/offline_ucdb.log"
    if ( $status != 0 ) exit 3
end
python3 audit_flash_wake.py --reference-tx "$golden_tx" --output audit.json F1="$flash/build/F1" F2="$flash/build/F2" F3="$flash/build/F3" P1="$wake/build/P1" P2="$wake/build/P2" P3="$wake/build/P3" P4="$wake/build/P4" Flash_P2="$wake/build/Flash_P2"
exit $status
