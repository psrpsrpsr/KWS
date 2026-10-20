"""Create new hash-bound manifests, leaving the legacy corpus untouched."""
import argparse
from datetime import datetime
from pathlib import Path
import json
import sys
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools.kws_clean_dataset import build
parser=argparse.ArgumentParser()
parser.add_argument('--source',type=Path,default=Path(r'E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\data\speech_commands_v0.01'))
parser.add_argument('--output',type=Path,default=ROOT/'build'/('kws-clean-data-'+datetime.now().strftime('%Y%m%d-%H%M%S')))
if __name__=='__main__':
    args=parser.parse_args()
    print('OUTPUT='+str(args.output),flush=True)
    try:
        result=build(args.source,args.output,lambda s:print(s,flush=True))
        print(json.dumps(result,indent=2),flush=True)
    except Exception as exc:
        print('FAIL '+repr(exc),flush=True)
        raise
