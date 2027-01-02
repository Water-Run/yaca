# Author: WaterRun
# Date: 2027-01-02
# File: fetch-ia64.py
# Description: Verify and unpack the pinned source inputs for the experimental IA64 build.
from pathlib import Path
import re,hashlib,subprocess,concurrent.futures
r=Path(__file__).resolve().parents[2]; b=r/'build'/'ia64'; c=b/'cache'; c.mkdir(parents=True,exist_ok=True)
deps=(r/'tools/deps.lua').read_text()
items=[]
for name,body in re.findall(r'^    (\w+) = \{(.*?)^    \},',deps,re.M|re.S):
    vals=dict(re.findall(r'^        (\w+) = "([^"]+)"',body,re.M))
    if name in ('mingw_crt','luainstaller'):continue
    items.append((name,vals))
def fetch(it):
 name,v=it; dest=c/v['file']
 if not dest.exists() or hashlib.sha256(dest.read_bytes()).hexdigest()!=v['sha256']:
    subprocess.run(['curl','-fL','--retry','1','-sS','--max-time','150',v['url'],'-o',str(dest)],check=True)
 assert hashlib.sha256(dest.read_bytes()).hexdigest()==v['sha256'],name
 print(name,'verified',flush=True)
 if 'directory' in v:
    dst=b/'deps';dst.mkdir(exist_ok=True)
    if dest.suffix=='.zip': subprocess.run(['unzip','-q','-o',dest,'-d',dst],check=True)
    else: subprocess.run(['tar','-xf',dest,'-C',dst],check=True)
failed=False
with concurrent.futures.ThreadPoolExecutor(4) as pool:
 for f in [pool.submit(fetch,i) for i in items]:
  try:f.result()
  except Exception as e:print('FAIL',e,flush=True);failed=True
if failed: raise SystemExit(1)
