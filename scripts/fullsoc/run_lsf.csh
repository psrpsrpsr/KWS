#!/bin/csh -f
# Site entry: submit through bsub; do not run EDA on the login host.
set project_root="$1"
shift argv
source /apps/EDAs/cshrc/cshrc_mentor2023p
setenv MTI_VCO_MODE 64
hostname
python3 "$project_root/scripts/fullsoc/run_questa.py" $argv:q
set result=$status
exit $result
