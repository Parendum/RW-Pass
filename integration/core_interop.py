#!/usr/bin/env python3
"""Real C-ABI / KeePassXC interoperability checks. Uses disposable test vaults."""
import ctypes
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
library = Path(sys.argv[1]) if len(sys.argv)>1 else root/'core/target/release/librw_pass_core.so'
lib=ctypes.CDLL(str(library.resolve()))
lib.rw_call.argtypes=[ctypes.c_char_p];lib.rw_call.restype=ctypes.c_void_p
lib.rw_free.argtypes=[ctypes.c_void_p];lib.rw_free.restype=None

def invoke(op, expect=None, **args):
    pointer=lib.rw_call(json.dumps(dict(op=op,**args)).encode())
    assert pointer, 'Null C ABI reply'
    try: response=json.loads(ctypes.string_at(pointer))
    finally: lib.rw_free(pointer)
    if expect:
        assert not response['ok'] and response['code']==expect, response
        return response
    assert response['ok'], response
    return response['data']

def xc(*args, input='interop-master\n'):
    result=subprocess.run(['keepassxc-cli',*map(str,args)],input=input,text=True,capture_output=True)
    assert result.returncode==0, f'KeePassXC {args[0]} failed: {result.stderr}'
    return result.stdout

with tempfile.TemporaryDirectory(prefix='rw-pass-interop-') as temp:
    folder=Path(temp); path=folder/'rust.kdbx'; imported=folder/'keepassxc.kdbx'
    v=invoke('create',path=str(path),password='interop-master',name='Interoperability')
    assert not v['dirty']
    assert path.read_bytes().startswith(bytes.fromhex('03d9a29a67fb4bb5'))
    assert path.stat().st_mode & 0o077 == 0
    v=invoke('create_group',name='Work')
    group=next(g['id'] for g in v['groups'] if g['name']=='Work')
    v=invoke('upsert_entry',entry=dict(group_id=group,title='Unicode 🔐',username='tést@example.org',password='temporary-test-secret',url='https://example.org',notes='Line one\nLine two'))
    assert v['dirty']
    invoke('lock',expect='dirty_vault')
    invoke('save')
    assert xc('show','-q','-s','-a','Password',path,'Work/Unicode 🔐').strip()=='temporary-test-secret'
    invoke('lock')
    invoke('open',path=str(path),password='wrong',expect='unlock_failed')
    assert invoke('status')['unlocked'] is False
    v=invoke('open',path=str(path),password='interop-master')
    assert v['entries'][0]['username']=='tést@example.org'
    entry=v['entries'][0]
    invoke('upsert_entry',entry=dict(id=entry['id'],password='updated-test-secret'))
    v=invoke('save')
    assert v['entries'][0]['history_count']>=1
    assert xc('show','-q','-s','-a','Password',path,'Work/Unicode 🔐').strip()=='updated-test-secret'
    # Verify actual serialized sibling order with an independent KDBX reader.
    root_id=next(g['id'] for g in v['groups'] if g['parent_id'] is None)
    groups={}
    for name in ('Zulu', 'Alpha', 'Middle'):
        v=invoke('create_group',name=name,parent_id=root_id)
        groups[name]=next(g['id'] for g in v['groups'] if g['name']==name)
    invoke('move_group',id=groups['Zulu'],parent_id=root_id,index=4)
    invoke('move_group',id=group,parent_id=groups['Middle'])
    invoke('save')
    xml=ET.fromstring(xc('export','-q',path))
    xml_root=xml.find('Root/Group')
    assert [g.findtext('Name') for g in xml_root.findall('Group')]==['Alpha','Middle','Zulu']
    middle=next(g for g in xml_root.findall('Group') if g.findtext('Name')=='Middle')
    assert middle.findtext('Group/Name')=='Work'
    assert xc('show','-q','-s','-a','Password',path,'Middle/Work/Unicode 🔐').strip()=='updated-test-secret'
    invoke('lock')
    v=invoke('open',path=str(path),password='interop-master')
    assert [g['name'] for g in v['groups'] if g['parent_id']==root_id]==['Alpha','Middle','Zulu']
    assert next(g for g in v['groups'] if g['id']==group)['parent_id']==groups['Middle']
    invoke('sort_groups',id=root_id,descending=True)
    invoke('save')
    xml=ET.fromstring(xc('export','-q',path))
    assert [g.findtext('Name') for g in xml.findall('Root/Group/Group')]==['Zulu','Middle','Alpha']
    # Entry moves append to the target, preserving IDs, content and edit history.
    before=invoke('list')
    original=next(e for e in before['entries'] if e['id']==entry['id'])
    v=invoke('upsert_entry',entry=dict(group_id=group,title='Second moved entry',password='second-test-only'))
    second=next(e for e in v['entries'] if e['title']=='Second moved entry')
    v=invoke('move_entries',ids=[entry['id'],second['id'],entry['id']],group_id=groups['Alpha'])
    assert next(e for e in v['entries'] if e['id']==entry['id'])['history_count']==original['history_count']
    invoke('save')
    xml=ET.fromstring(xc('export','-q',path))
    alpha=next(g for g in xml.findall('Root/Group/Group') if g.findtext('Name')=='Alpha')
    titles=[next(s.findtext('Value') for s in e.findall('String') if s.findtext('Key')=='Title') for e in alpha.findall('Entry')]
    assert titles==['Unicode 🔐','Second moved entry']
    assert xc('show','-q','-s','-a','Password',path,'Alpha/Unicode 🔐').strip()=='updated-test-secret'
    assert xc('show','-q','-s','-a','Password',path,'Alpha/Second moved entry').strip()=='second-test-only'
    invoke('lock')
    v=invoke('open',path=str(path),password='interop-master')
    for id in (entry['id'],second['id']):
        assert next(e for e in v['entries'] if e['id']==id)['group_id']==groups['Alpha']
    assert next(e for e in v['entries'] if e['id']==entry['id'])['history_count']==original['history_count']
    invoke('lock')
    xc('db-create','-q','-p',imported,input='interop-master\ninterop-master\n')
    xc('add','-q','-u','from-xc','--url','https://example.net','-p',imported,'Imported',input='interop-master\nfrom-keepassxc-secret\n')
    v=invoke('open',path=str(imported),password='interop-master')
    assert v['entries'][0]['password']=='from-keepassxc-secret'
    invoke('upsert_entry',entry=dict(id=v['entries'][0]['id'],notes='Modified in RW Pass'))
    invoke('save')
    assert xc('show','-q','-a','Notes',imported,'Imported').strip()=='Modified in RW Pass'
    # External changes are detected without replacing either client\'s data.
    v=invoke('list'); invoke('upsert_entry',entry=dict(id=v['entries'][0]['id'],notes='Unsaved local changes'))
    xc('add','-q','-u','other-client',imported,'External change')
    previous=imported.read_bytes()
    invoke('save',expect='conflict')
    assert imported.read_bytes()==previous
    recovered=folder/'recovered.kdbx'
    invoke('save_as',path=str(recovered))
    assert xc('show','-q','-a','Notes',recovered,'Imported').strip()=='Unsaved local changes'
    assert imported.read_bytes()==previous
    invoke('lock')
    assert invoke('status')['unlocked'] is False
    invoke('list',expect='locked')
    for length in (12,24,64,128):
        value=invoke('generate',length=length,uppercase=True,lowercase=True,digits=True,symbols=True)['password']
        assert len(value)==length and any(c.islower() for c in value) and any(c.isupper() for c in value) and any(c.isdigit() for c in value) and any(not c.isalnum() for c in value)
    # Advanced options pass through the same public bridge used by Flutter.
    hex_result=invoke('generate',mode='password',length=50,
        character_groups=['uppercase','digits'],excluded_chars='GHIJKLMNOPQRSTUVWXYZ',
        exclude_similar=False,ensure_each_group=True)
    assert len(hex_result['password'])==50 and set(hex_result['password']) <= set('0123456789ABCDEF')
    assert hex_result['characters']==50 and hex_result['entropy_bits']>0
    unicode_result=invoke('generate',mode='password',length=16,character_groups=[],
        additional_chars='é雪🔐',excluded_chars='é',exclude_similar=False,ensure_each_group=False)
    assert len(unicode_result['password'])==16 and set(unicode_result['password']) <= set('雪🔐')
    assert unicode_result['characters']==16
    phrase=invoke('generate',mode='passphrase',word_count=7,separator='::',word_case='title')
    words=phrase['password'].split('::')
    assert len(words)==7 and all(word[0].isupper() and word[1:] == word[1:].lower() for word in words)
    assert 90 < phrase['entropy_bits'] < 91
    assert phrase['characters']==len(phrase['password'])
print('PASS: C ABI, encrypted permissions, Unicode, group order/moves/sorting, batch entry moves/history, wrong password, bidirectional KeePassXC compatibility, external edit conflict/recovery, locking and generator.')
