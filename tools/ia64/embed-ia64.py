# Author: WaterRun
# Date: 2027-01-02
# File: embed-ia64.py
# Description: Generate the embedded Lua modules with IA64-specific display labels.
from pathlib import Path
import re
r=Path(__file__).resolve().parents[2]
p=r/'build/ia64/gen/embedded.c'
def port_text(data,name):
 s=data.decode('utf-8')
 if name=='src/main.lua':
  s=s.replace(' x86\\n',' ia64\\n').replace('platform = "x86"','platform = "ia64"')
 elif name=='src/yaca/agent/prompt.lua':
  s=s.replace('line = line .. (info.wow64 and ", 64-bit Windows" or ", 32-bit Windows")','line = line .. ", 64-bit Windows (IA64)"').replace(' / yaca x86',' / yaca ia64')
 elif name=='src/yaca/i18n.lua':
  s=re.sub(r'about_x86 = "[^"]+"','about_x86 = "IA64 64-bit"',s)
 else:return data
 # Match CRLF checkout and PowerShell source edits used for the verified proof.
 s=s+'\r\n'
 return s.encode('utf-8')

with p.open('w', encoding='ascii', newline='\n') as f:
 f.write('#include <stddef.h>\nstruct module {const char *name; const char *source; size_t size;};\n')
 files=sorted((r/'src').rglob('*.lua'))
 for i,x in enumerate(files):
  raw=port_text(x.read_bytes(),x.relative_to(r).as_posix())
  f.write('static const unsigned char mod'+str(i)+'[]={\n'+',\n'.join(','.join(map(str,raw[j:j+40])) for j in range(0,len(raw),40))+'};\n')
 f.write('const struct module yaca_modules[]={\n')
 for i,x in enumerate(files):
  n=x.relative_to(r/'src').with_suffix('').as_posix().replace('/','.')
  f.write('{"'+n+'",(const char*)mod'+str(i)+',sizeof(mod'+str(i)+')},\n')
 f.write('{0,0,0}};\n')
print(len(files),p.stat().st_size)
