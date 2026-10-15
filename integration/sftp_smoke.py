#!/usr/bin/env python3
"""Exercise the real Rust SFTP transport against a supplied disposable server.
Usage: sftp_smoke.py PORT PRIVATE_KEY REMOTE_TEST_DIRECTORY [LIBRARY]
The remote directory must be dedicated to testing and accessible on this host.
"""
import ctypes,json,os,subprocess,sys,tempfile
from pathlib import Path
root=Path(__file__).resolve().parents[1]
port=int(sys.argv[1]); key=Path(sys.argv[2]); remote_dir=Path(sys.argv[3])
library=Path(sys.argv[4]) if len(sys.argv)>4 else root/'core/target/release/librw_pass_core.so'
lib=ctypes.CDLL(str(library.resolve()));lib.rw_call.argtypes=[ctypes.c_char_p];lib.rw_call.restype=ctypes.c_void_p;lib.rw_free.argtypes=[ctypes.c_void_p]
def call(op,expect=None,**args):
 p=lib.rw_call(json.dumps(dict(op=op,**args)).encode())
 try:r=json.loads(ctypes.string_at(p))
 finally:lib.rw_free(p)
 if expect:
  assert not r['ok'] and r['code']==expect,r
  return r
 assert r['ok'],r
 return r['data']
def add_remote(path,title):
 r=subprocess.run(['keepassxc-cli','add','-q','-u','remote-user',str(path),title],input='sftp-test-master\n',text=True,capture_output=True)
 assert r.returncode==0,r.stderr
with tempfile.TemporaryDirectory(prefix='rw-pass-sftp-client-') as tmp:
 local=Path(tmp)/'cache.kdbx'; remote=remote_dir/('remote-'+Path(tmp).name+'.kdbx')
 config=dict(host='127.0.0.1',port=port,username=os.environ['USER'],private_key_path=str(key),remote_path=str(remote))
 pin=call('sftp_probe',config=config)['fingerprint'];assert pin.startswith('SHA256:')
 call('create',path=str(local),password='sftp-test-master',name='SFTP test')
 call('sync',expect='pin_required',config=config,cache_path=str(local))
 config['host_key_sha256']='SHA256:'+'A'*43
 call('sync',expect='host_key_changed',config=config,cache_path=str(local))
 config['host_key_sha256']=pin
 assert call('sync',config=config,cache_path=str(local))['state']=='uploaded'
 assert local.read_bytes()==remote.read_bytes()
 assert call('sync',config=config,cache_path=str(local))['state']=='unchanged'
 # Local edits are entirely offline until explicitly synchronized.
 call('upsert_entry',entry=dict(title='Offline edit',username='local-user',password='sftp-test-secret',url='https://example.org'))
 call('save'); assert local.read_bytes()!=remote.read_bytes()
 assert call('sync',config=config,cache_path=str(local))['state']=='uploaded'
 assert local.read_bytes()==remote.read_bytes()
 add_remote(remote,'Remote edit')
 result=call('sync',config=config,cache_path=str(local));assert result['state']=='downloaded'
 assert any(e['title']=='Remote edit' for e in result['vault']['entries'])
 # Two independent edits must fail while preserving both encrypted copies.
 call('upsert_entry',entry=dict(title='Diverging local',username='',password='',url=''))
 call('save');add_remote(remote,'Diverging remote')
 local_before=local.read_bytes();remote_before=remote.read_bytes()
 call('sync',expect='conflict',config=config,cache_path=str(local))
 assert local.read_bytes()==local_before and remote.read_bytes()==remote_before
 metadata=Path(str(local)+'.rwpass-sync.json').read_text()
 assert 'sftp-test-secret' not in metadata and 'sftp-test-master' not in metadata
 call('lock')
 imported=Path(tmp)/'downloaded.kdbx'
 assert call('sftp_download',config=config,cache_path=str(imported))['state']=='downloaded'
 assert imported.read_bytes()==remote.read_bytes()
 result=call('open',path=str(imported),password='sftp-test-master')
 assert any(e['title']=='Diverging remote' for e in result['entries'])
 call('upsert_entry',entry=dict(title='Unsynced download',username='',password='',url=''))
 call('save');original=imported.read_bytes()
 call('sftp_download',expect='conflict',config=config,cache_path=str(imported))
 assert imported.read_bytes()==original
 call('lock')
 remote.unlink()
 for backup in remote.parent.glob(remote.name+'.rwpass-backup-*'):backup.unlink()
print('PASS: real SFTP probe/pinning, wrong-key rejection, upload, offline edit/upload, remote download, divergence preservation, encrypted cache and safe download.')
