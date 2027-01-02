from pathlib import Path
import subprocess,os
r=Path(__file__).resolve().parents[2]
b=r/'build/ia64';b.mkdir(parents=True,exist_ok=True)
rc=(r/'native/yaca.rc').read_text()
rc=rc.replace('1 24 "yaca.manifest"','1 24 "../ports/ia64/yaca-ia64.manifest"')
p=b/'yaca-ia64-generated.rc';p.write_text(rc,encoding='ascii')
env=os.environ.copy()
env['INCLUDE']=os.environ['YACA_IA64_SDK_INCLUDE']+';'+os.environ['YACA_IA64_VC_INCLUDE']
subprocess.run([os.environ['YACA_IA64_RC'],'/nologo','/fo',str(b/'yaca.res'),str(p)],cwd=r/'native',env=env,check=True)
