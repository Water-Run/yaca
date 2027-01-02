# Author: WaterRun
# Date: 2027-01-02
# File: build-resources.py
# Description: Generate and compile the IA64 application resources without editing default x86 resources.
from pathlib import Path
import subprocess,os
r=Path(__file__).resolve().parents[2]
b=r/'build/ia64';b.mkdir(parents=True,exist_ok=True)
rc=(r/'native/yaca.rc').read_text()
# Preserve the exact tested manifest resource, including its final CRLF.
manifest=b/'yaca-ia64.manifest'
source=(r/'native/ia64/yaca.manifest').read_bytes()
assert source.endswith(b'\n')
manifest.write_bytes(source.rstrip(b'\n')+b'\n\r\n')
rc=rc.replace('1 24 "yaca.manifest"',f'1 24 "{manifest.as_posix()}"')
p=b/'yaca-ia64-generated.rc';p.write_text(rc,encoding='ascii')
env=os.environ.copy()
env['INCLUDE']=os.environ['YACA_IA64_SDK_INCLUDE']+';'+os.environ['YACA_IA64_VC_INCLUDE']
subprocess.run([os.environ['YACA_IA64_RC'],'/nologo','/fo',str(b/'yaca.res'),str(p)],cwd=r/'native',env=env,check=True)
