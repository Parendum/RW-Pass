#!/usr/bin/env python3
"""Run the actual background fill script against disposable Chromium login forms.
This supplementary DOM harness stubs native transport; browser_installed.py
exercises the complete installed extension/native host/Flutter/Rust chain.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import json,re,subprocess,tempfile,threading
root=Path(__file__).resolve().parents[1]
background=(root/'browser/extension/background.js').read_text()
cases={'success':'<form><input autocomplete="username"><input type="password"></form>',
       'cross_origin':'<form action="https://other.example/login"><input type="text"><input type="password"></form>',
       'ambiguous':'<input type="password"><input type="password">',
       'hidden':'<input type="password" style="display:none">',
       'denied':'<input type="password">',
       'navigation':'<input type="password">'}
class Handler(BaseHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_GET(self):
  case=self.path.strip('/');form=cases.get(case,'')
  mock="""
let messageHandler;
let tabReads=0;
window.chrome={tabs:{get:async()=>({id:1,url:CASE==='navigation'&&++tabReads>1?'https://other.example':location.href}),onRemoved:{addListener:()=>{}}},
 runtime:{id:'dom-test',getURL:path=>'test-extension://dom-test/'+path,onMessage:{addListener:handler=>messageHandler=handler},
 connectNative:()=>{let receive;return{onMessage:{addListener:handler=>receive=handler},onDisconnect:{addListener:()=>{}},disconnect:()=>{},postMessage:()=>setTimeout(()=>receive(CASE==='denied'?{ok:false,error:'Request declined.'}:{ok:true,data:{username:'test-user',password:'test-secret'}}),10)}}},
 scripting:{executeScript:async spec=>[{result:spec.func(...spec.args)}]}};
""".replace('CASE',json.dumps(case))
  final="""
messageHandler({op:'fill',tabId:1},{id:'dom-test',url:'test-extension://dom-test/popup.html'},()=>{});
setTimeout(()=>{
 const pass=document.querySelector('input[type=password]');const success=CASE==='success';
 const ok=success?pass.value==='test-secret'&&document.querySelector('[autocomplete=username]').value==='test-user':pass.value==='';
 const result=document.createElement('pre');result.id='result';result.textContent=JSON.stringify({ok,status:statuses.get(1)});document.body.append(result);
},200);
""".replace('CASE',json.dumps(case))
  html='<html><body>'+form+'<script>'+mock+background+final+'</script></body></html>'
  self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8');self.end_headers();self.wfile.write(html.encode())
server=ThreadingHTTPServer(('127.0.0.1',0),Handler);threading.Thread(target=server.serve_forever,daemon=True).start()
try:
 with tempfile.TemporaryDirectory(prefix='rw-pass-chromium-test-') as profile:
  for case in cases:
   result=subprocess.run(['chromium','--headless','--disable-gpu','--no-first-run','--no-default-browser-check','--disable-background-networking','--disable-sync',f'--user-data-dir={profile}','--dump-dom','--virtual-time-budget=1500',f'http://127.0.0.1:{server.server_port}/{case}'],capture_output=True,text=True,timeout=30)
   match=re.search(r'<pre id="result">(.*?)</pre>',result.stdout)
   assert match, f'No Chromium DOM result for {case}: {result.stderr[-500:]}'
   data=json.loads(match.group(1));assert data['ok'],f'{case}: {data}'
   print(f'PASS browser DOM: {case} — {data["status"]}')
finally:server.shutdown()
