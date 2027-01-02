/*
Author: WaterRun
Date: 2027-01-02
File: crt-compat.c
Description: IA64-only compatibility routines for the legacy Microsoft C runtime and SDK UUID libraries.
*/
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
/* Convert C99 length modifiers to VC10 I64 while retaining flags and precision.
 * @param s const char* Input format.
 * @return char* result Allocated translated format, or NULL on allocation failure.
 * @ownership Caller frees the returned string.
 */
static char *fmt64(const char *s){
 size_t n=strlen(s);char *d=malloc(n*3+1),*w=d;if(!d)return NULL;
 while(*s){if(*s!='%'){*w++=*s++;continue;}*w++=*s++;if(*s=='%'){*w++=*s++;continue;}
  while(*s&&strchr("-+ #0.*0123456789",*s))*w++=*s++;
  if(*s=='z'||*s=='j'||(s[0]=='l'&&s[1]=='l')){if(*s=='l')s+=2;else s++;*w++='I';*w++='6';*w++='4';}
  if(*s)*w++=*s++;
 }*w=0;return d;
}
/** C99-compatible formatted length and bounded output on the VC10 CRT.
 * @param buf char* Output buffer, optional when cap is zero.
 * @param cap size_t Buffer size.
 * @param fmt const char* Format string.
 * @param ap va_list Input arguments.
 * @return int result Required length, or negative on error.
 * @effect Writes a bounded NUL-terminated output when cap is positive.
 */
int vsnprintf(char *buf,size_t cap,const char *fmt,va_list ap){
 char *f=fmt64(fmt);if(!f)return -1;va_list a,b;__builtin_va_copy(a,ap);__builtin_va_copy(b,ap);
 int n=_vscprintf(f,a);__builtin_va_end(a);
 if(cap){_vsnprintf(buf,cap,f,b);buf[cap-1]=0;}
 __builtin_va_end(b);free(f);return n;
}
/** Format variable arguments using the compatible vsnprintf.
 * @param b char* Output buffer.
 * @param n size_t Buffer size.
 * @param f const char* Format string.
 * @param ... Variadic format arguments.
 * @return int result Required output length or negative on error.
 * @effect Writes bounded output.
 */
int snprintf(char* b,size_t n,const char* f,...){va_list ap;va_start(ap,f);int v=vsnprintf(b,n,f,ap);va_end(ap);return v;}
/* These four COM identifiers are declared in SDK7.0A but missing from its IA64 uuid.lib. */
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
const CLSID CLSID_MMDeviceEnumerator={0xbcde0395,0xe52f,0x467c,{0x8e,0x3d,0xc4,0x57,0x92,0x91,0x69,0x2e}};
const IID IID_IMMDeviceEnumerator={0xa95664d2,0x9614,0x4f35,{0xa7,0x46,0xde,0x8d,0xb6,0x36,0x17,0xe6}};
const IID IID_IAudioClient={0x1cb9ad4c,0xdbfa,0x4c32,{0xb1,0x78,0xc2,0xf5,0x68,0xa7,0x03,0xb2}};
const IID IID_IAudioRenderClient={0xf294acfc,0x3146,0x4483,{0xa7,0xbf,0xad,0xdc,0xa7,0xc2,0x60,0xe2}};
/** Duplicate a NUL-terminated string using the VC10 CRT.
 * @param s const char* Input string.
 * @return char* result Allocated duplicate or NULL.
 * @ownership Caller frees the returned string.
 */
char* strdup(const char *s){return _strdup(s);}
