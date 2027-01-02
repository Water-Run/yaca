# Author: WaterRun
# Date: 2027-01-02
# File: build-ia64.py
# Description: Build the isolated, experimental IA64 native and pinned dependency objects.
from pathlib import Path
import re,shutil,subprocess,concurrent.futures,os,sys
r=Path(__file__).resolve().parents[2]; b=r/'build/ia64'; d=b/'deps'; g=b/'gen'; o=b/'obj'; l=b/'logs'
for x in (g,o,l,g/'pcre2/include',g/'pcre2/build',g/'yaml',g/'compat'):x.mkdir(parents=True,exist_ok=True)
for h in (r/'native/ia64/compat').glob('*.h'):shutil.copy2(h,g/'compat'/h.name)
lua=d/'lua-5.5.1/src'; tls=d/'mbedtls-3.6.8'; z=d/'zlib-1.4'; md=d/'md4c-0.6.0/src'; exp=d/'expat-2.11.0/lib'; ar=d/'libarchive-3.8.12/libarchive'; sql=d/'sqlite-amalgamation-3530400'; lpeg=d/'lpeg-1.1.0'; pcre=d/'pcre2-10.50/src'; yaml=d/'yaml-0.2.7'
# mirrors build.lua generated sources, exact source values
def embed(src,out,n,subtract=False):
 s=src.read_bytes()
 (g/out).write_text('#include <stddef.h>\nconst char '+n+'[]={\n'+',\n'.join(','.join(map(str,s[i:i+24])) for i in range(0,len(s),24))+',0};\nconst size_t '+n+'_size=sizeof('+n+')'+('-1' if subtract else '')+';\n')
embed(b/'cache/cacert-2026-12-03.pem','ca_bundle.c','yaca_ca_bundle')
embed(lpeg/'re.lua','lpeg_re.c','yaca_lpeg_re',True)
shutil.copy(b/'cache/stb_image-2.34.h',g/'stb_image.h')
for n,src,dest in (('pcre2.h','pcre2.h.generic','pcre2/include'),('config.h','config.h.generic','pcre2/build'),('pcre2_chartables.c','pcre2_chartables.c.dist','pcre2/build')):shutil.copy(pcre/src,g/dest/n)
(g/'yaml/config.h').write_text('#define YAML_VERSION_MAJOR 0\n#define YAML_VERSION_MINOR 2\n#define YAML_VERSION_PATCH 7\n#define YAML_VERSION_STRING "0.2.7"\n')
svg=(r/'logo.svg').read_text(); layers={}
for m in re.findall(r'<circle\s+([^>]+)/>',svg):
 a=dict(re.findall(r'([\w-]+)="([^"]+)"',m))
 if 'id' in a:layers[a['id']]=a
rows=[]
for name in ['orbit','planet','eye','pupil','smile','satellite','moonEye','moonPupil','moonSmile']:
 a=layers[name]; on,off=map(float,a.get('stroke-dasharray','0 0').split()); ratio=float(re.search(r'scale\(1 ([\d.]+)\)',a['transform'])[1]) if 'transform'in a else 1
 rows.append('  {'+', '.join(f'{x:.8f}' for x in [float(a['cx']),float(a['cy']),float(a['r']),float(a.get('stroke-width',0)),on,off,-float(a.get('stroke-dashoffset',0)),ratio])+', 0x'+(a.get('stroke') or a['fill']).removeprefix('#')+'},')
(g/'mark.inc').write_text('static const mark_circle artwork[] = {\n'+'\n'.join(rows)+'\n};\n')
curve=re.search(r' d="M([\d. C]+)V0Z"',(r/'third_party/brands/github.svg').read_text())[1]
points=[(int(float(x)*100+.5),int(float(y)*100+.5)) for x,y in re.findall(r'([\d.]+) ([\d.]+)',curve)]
(g/'github.inc').write_text('static const short github_points[] = {\n'+'\n'.join(f'{x}, {y},' for x,y in points)+'\n};\n')
# use upstream pinned patches once
for patch,loc in [(r/'third_party/patches/mbedtls-3.6.8-winxp.patch',tls),(r/'third_party/patches/pcre2-10.50-line-start.patch',pcre.parent)]:
 stamp=loc/'.ia64-patched'
 if not stamp.exists():
  subprocess.run(['patch','-p1','-i',str(patch)],cwd=loc,check=True);stamp.touch()
vc=Path(os.environ['YACA_IA64_VC_INCLUDE']); sdk=Path(os.environ['YACA_IA64_SDK_INCLUDE'])
clang=Path(os.environ['YACA_IA64_CLANG'])
base=[str(clang),'--target=ia64-pc-windows-msvc','-std=c11','-fms-extensions','-fms-compatibility-version=16.00','-O0','-DNDEBUG','-D_WIN32_WINNT=0x0601','-DWINVER=0x0601','-D_CRT_SECURE_NO_WARNINGS','-D_CRT_NONSTDC_NO_DEPRECATE','-D_USE_MATH_DEFINES','-Wno-ignored-attributes','-isystem',str(vc),'-isystem',str(sdk),'-I'+str(g/'compat'),'-include',str(g/'compat/ia64_compat.h')]
allinc=[lua,tls/'include',md,exp,r/'native',g,ar,sql,g/'pcre2/include',yaml/'include',z,lpeg]
jobs=[]
def group(n,src,inc,flags):
 for f in src:
  jobs.append((n,f,[*inc],flags))
group('lua',[f for f in lua.glob('*.c') if f.name not in ['lua.c','luac.c','onelua.c']], [lua],[])
group('zlib',[z/(x+'.c') for x in ['adler32','compress','crc32','deflate','inffast','inflate','inftrees','trees','uncompr','zutil']],[z],[])
group('tls',list((tls/'library').glob('*.c')),[tls/'include',tls/'library',r/'native'],['-include',str(r/'native/clock64.h')])
group('yaca',list((r/'native').glob('*.c'))+[g/'ca_bundle.c',g/'lpeg_re.c',md/'md4c.c',md/'entity.c']+[exp/(x+'.c') for x in ['xmlparse','xmlrole','xmltok','xcs']],allinc,['-DXML_STATIC','-DPCRE2_STATIC','-DLIBARCHIVE_STATIC','-DYAML_DECLARE_STATIC'])
group('archive',[ar/(x+'.c') for x in ('archive_entry archive_entry_sparse archive_entry_xattr archive_read archive_read_open_memory archive_read_support_filter_gzip archive_read_support_format_cab archive_read_support_format_rar archive_read_support_format_rar5 archive_read_support_format_tar archive_string archive_string_sprintf archive_time archive_util archive_virtual archive_windows archive_blake2sp_ref archive_blake2s_ref archive_acl archive_check_magic archive_crc32 archive_ppmd7 archive_read_support_format_zip archive_read_support_format_raw archive_read_support_format_iso9660 archive_cryptor archive_hmac archive_ppmd8 archive_rb archive_read_add_passphrase').split()],[r/'native/archive_port',ar,z],['-DHAVE_CONFIG_H=1','-DLIBARCHIVE_STATIC','-DNTDDI_VERSION=0x06010000'])
group('sqlite',[sql/'sqlite3.c'],[sql],['-D'+x for x in ('SQLITE_THREADSAFE=0 SQLITE_OMIT_LOAD_EXTENSION SQLITE_DEFAULT_MEMSTATUS=0 SQLITE_OMIT_DEPRECATED SQLITE_DQS=0 SQLITE_MAX_EXPR_DEPTH=200 SQLITE_OMIT_SHARED_CACHE SQLITE_OMIT_PROGRESS_CALLBACK SQLITE_OMIT_DECLTYPE SQLITE_OMIT_AUTOINIT SQLITE_LIKE_DOESNT_MATCH_BLOBS SQLITE_WIN32_NO_ANSI SQLITE_ENABLE_MATH_FUNCTIONS').split()])
group('lpeg',[lpeg/(x+'.c') for x in ('lpcap lpcode lpcset lptree lpvm').split()],[lpeg,lua],[])
group('pcre',[g/'pcre2/build/pcre2_chartables.c']+[pcre/('pcre2_'+x+'.c') for x in ('auto_possess chkdint compile compile_cgroup compile_class context error extuni find_bracket match match_data newline ord2utf pattern_info script_run string_utils study tables ucd valid_utf xclass').split()],[g/'pcre2/build',g/'pcre2/include',pcre],['-DHAVE_CONFIG_H','-DPCRE2_CODE_UNIT_WIDTH=8','-DPCRE2_STATIC','-DSUPPORT_UNICODE','-DHAVE_STDINT_H','-DHAVE_INTTYPES_H'])
group('yaml',[yaml/'src'/(x+'.c') for x in ['api','reader','scanner','parser']],[g/'yaml',yaml/'include'],['-DHAVE_CONFIG_H','-DYAML_DECLARE_STATIC'])
def build(j):
 n,f,inc,flags=j; dst=o/(n+'-'+f.stem+'.obj'); log=l/(n+'-'+f.stem+'.log')
 if dst.exists() and ('--retry' in sys.argv):return n,f.name,0
 p=subprocess.run(base+['-I'+str(x) for x in inc]+flags+['-c',str(f),'-o',str(dst)],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
 log.write_bytes(p.stdout)
 return n,f.name,p.returncode
failed=0
with concurrent.futures.ThreadPoolExecutor(3) as pool:
 for n,f,k in pool.map(build,jobs):
  print(('PASS' if k==0 else 'FAIL'),n,f,flush=True)
  failed += k!=0
if failed: sys.exit(1)
