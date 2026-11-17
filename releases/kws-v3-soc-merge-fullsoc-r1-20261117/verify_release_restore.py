from pathlib import Path
import hashlib
import json
import subprocess
import sys
import zipfile

root=Path(__file__).resolve().parents[2]
release=root/'releases/kws-v3-soc-merge-fullsoc-r1-20261117'
destination=root/'build/fullsoc_20261117/release_restore_check'
destination.mkdir(exist_ok=False)
manifest=json.loads((release/'manifest.json').read_text())
for name,entry in manifest['archives'].items():
    archive=release/name
    assert hashlib.sha256(archive.read_bytes()).hexdigest()==entry['sha256']
    with zipfile.ZipFile(archive) as source:
        assert source.testzip() is None
        expected={n:v for n,v in manifest['files'].items() if v['archive']==name}
        assert len(source.namelist())==len(set(source.namelist())) and set(source.namelist())==set(expected)
        for member,metadata in expected.items():
            path=(destination/member).resolve()
            assert path.is_relative_to(destination.resolve())
            content=source.read(member)
            assert len(content)==metadata['bytes'] and hashlib.sha256(content).hexdigest()==metadata['sha256']
            path.parent.mkdir(parents=True,exist_ok=True); path.write_bytes(content)
helper=destination/'sources/evidence_helpers/build/fullsoc_20261117/verify_and_restore_inputs.py'
receipt=destination/'restored_input_verification.json'
subprocess.check_call([sys.executable,'-B',str(helper),'--assets',str(destination),
    '--runs',str(destination/'runs/final'),'--out',str(receipt)])
data=json.loads(receipt.read_text())
assert data['passed'] and len(data['runs'])==6 and all(r['reported_passed'] for r in data['runs'].values())
verification={'passed':True,'scope':'Archive CRC/member SHA and clean extraction; shared inputs reconstructed byte-for-byte, no RTL rerun',
    'archived_files':len(manifest['files']),'archives':manifest['archives'],
    'manifest_sha256':hashlib.sha256((release/'manifest.json').read_bytes()).hexdigest(),
    'restored_input_receipt_sha256':hashlib.sha256(receipt.read_bytes()).hexdigest(),
    'restored_runs':data['runs']}
(release/'verification.json').write_text(json.dumps(verification,indent=2)+'\n')
print('RELEASE_RESTORE_PASS',len(manifest['files']))
