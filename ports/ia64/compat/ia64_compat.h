#ifndef YACA_IA64_COMPAT_H
#define YACA_IA64_COMPAT_H
#include <stdint.h>
#include <stddef.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <io.h>
#include <process.h>
typedef intptr_t ssize_t;
typedef int pid_t;
typedef unsigned short mode_t;
#ifndef INFINITY
#define INFINITY (__builtin_inff())
#endif
#ifndef NAN
#define NAN (__builtin_nanf(""))
#endif
#define strtoll _strtoi64
#define strtoull _strtoui64
int snprintf(char *,size_t,const char *, ...);
int vsnprintf(char *,size_t,const char *,va_list);
#ifndef SSIZE_MAX
#define SSIZE_MAX INTPTR_MAX
#endif
#endif

