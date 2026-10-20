"""Download checksum-pinned official Speech Commands v2 archives and extract safely."""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path,PurePosixPath
import shutil
import tarfile
import time
import urllib.request

ROOT=Path(__file__).resolve().parents[1]
CHECKSUM_SOURCE='https://raw.githubusercontent.com/tensorflow/datasets/master/tensorflow_datasets/datasets/speech_commands/checksums.tsv'
ARCHIVES=[('speech_commands_v0.02.tar.gz',2428923189,'af14739ee7dc311471de98f5f9d2c9191b18aedfe957f4a6ff791c709868ff58'),
          ('speech_commands_test_set_v0.02.tar.gz',112563277,'cc2a00c1147c2254e9be3fa0f779d8c17421dc349b86366567a8edfa9acd51df')]


def sha(path):
    h=hashlib.sha256()
    with Path(path).open('rb') as f:
        for b in iter(lambda:f.read(8*1024*1024),b''): h.update(b)
    return h.hexdigest()


def safe_target(root,name):
    p=PurePosixPath(name)
    if p.is_absolute() or '..' in p.parts or '\\' in name or ':' in name:
        raise ValueError('unsafe archive path: '+name)
    target=root.joinpath(*p.parts).resolve()
    target.relative_to(root.resolve())
    return target


def download(folder,name,size,expected):
    dest=folder/name; part=folder/(name+'.part')
    url='https://storage.googleapis.com/download.tensorflow.org/data/'+name
    if dest.exists():
        if dest.stat().st_size!=size or sha(dest)!=expected: raise ValueError('existing archive integrity failure')
        return {'url':url,'size':size,'sha256':expected,'reused_verified':True}
    offset=part.stat().st_size if part.exists() else 0
    if offset>size: raise ValueError('oversized partial download')
    headers={}
    if offset: headers['Range']=f'bytes={offset}-'
    if offset<size:
        with urllib.request.urlopen(urllib.request.Request(url,headers=headers),timeout=60) as response:
            if offset and (response.status!=206 or not response.headers.get('Content-Range','').startswith(f'bytes {offset}-')):
                raise ValueError('server did not honor safe range resume')
            if not offset and response.status!=200: raise ValueError('unexpected download status')
            receipt={'url':url,'resolved_url':response.url,'headers':dict(response.headers),'size':size,'sha256':expected}
            last=time.monotonic()
            with part.open('ab' if offset else 'xb') as f:
                while True:
                    block=response.read(4*1024*1024)
                    if not block: break
                    f.write(block); offset+=len(block)
                    if offset>size: raise ValueError('download exceeds published size')
                    if time.monotonic()-last>15:
                        f.flush(); print(f'DOWNLOAD {name}: {offset}/{size} bytes ({100*offset/size:.1f}%)',flush=True); last=time.monotonic()
        (folder/(name+'.receipt.json')).write_text(json.dumps(receipt,indent=2)+'\n',encoding='utf-8')
    if part.stat().st_size!=size or sha(part)!=expected: raise ValueError('official archive checksum/size mismatch')
    part.replace(dest)
    print('VERIFIED '+name,flush=True)
    return {'url':url,'size':size,'sha256':expected,'reused_verified':False}


def extract(archive,root):
    done=root/'extraction_receipt.json'
    if done.exists(): return json.loads(done.read_text(encoding='utf-8'))
    root.mkdir(parents=True,exist_ok=True); count=0; total=0
    with tarfile.open(archive,mode='r|gz') as tf:
        for member in tf:
            target=safe_target(root,member.name)
            if member.isdir(): target.mkdir(parents=True,exist_ok=True); continue
            if not member.isfile() or member.size>64*1024*1024: raise ValueError('unsupported archive member')
            total+=member.size
            if total>12*1024**3: raise ValueError('expanded archive limit exceeded')
            target.parent.mkdir(parents=True,exist_ok=True)
            source=tf.extractfile(member)
            if target.exists():
                h=hashlib.sha256()
                for block in iter(lambda:source.read(1024*1024),b''): h.update(block)
                if target.stat().st_size!=member.size or sha(target)!=h.hexdigest(): raise ValueError('partial extraction conflict')
            else:
                with target.open('xb') as f: shutil.copyfileobj(source,f,length=1024*1024)
                if target.stat().st_size!=member.size: raise ValueError('incomplete extraction')
            count+=1
            if count%10000==0: print(f'EXTRACT {archive.name}: {count} files',flush=True)
    result={'archive':str(archive.resolve()),'archive_sha256':sha(archive),'files':count,'expanded_bytes':total}
    done.write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8'); return result


def main():
    p=argparse.ArgumentParser(); p.add_argument('--output',type=Path); args=p.parse_args()
    out=args.output or ROOT/'build'/('kws-v2-independent-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
    out=out.resolve(); out.relative_to((ROOT/'build').resolve()); out.mkdir(parents=True,exist_ok=True)
    print('OUTPUT='+str(out),flush=True)
    if shutil.disk_usage(out).free<12*1024**3: raise ValueError('insufficient disk headroom')
    folder=out/'archives'; folder.mkdir(exist_ok=True)
    report={'checksum_source':CHECKSUM_SOURCE,'started':datetime.now().isoformat(),'archives':[],'passed':False}
    try:
        for name,size,h in ARCHIVES:
            record=download(folder,name,size,h)
            record['extraction']=extract(folder/name,out/name.removesuffix('.tar.gz'))
            report['archives'].append(record)
        report['passed']=True
    except Exception as exc: report['error']=repr(exc); raise
    finally:
        (out/'download_report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
    print('DOWNLOAD_AND_EXTRACTION_PASS',flush=True)


if __name__=='__main__': main()
