/*
Author: WaterRun
Date: 2027-01-02
File: ia64_compat.h
Description: Compiler and C99 compatibility for the IA64 legacy Visual C++ SDK.
*/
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
/* Format variable arguments; implementation in crt-compat.c.
 * @param buf char* Output buffer.
 * @param cap size_t Buffer size.
 * @param fmt const char* Format string.
 * @param ... Variadic format arguments.
 * @return int result Required length or negative on error.
 */
int snprintf(char *buf,size_t cap,const char *fmt, ...);
/* Format a va_list; implementation in crt-compat.c.
 * @param buf char* Output buffer.
 * @param cap size_t Buffer size.
 * @param fmt const char* Format string.
 * @param ap va_list Input arguments.
 * @return int result Required length or negative on error.
 */
int vsnprintf(char *buf,size_t cap,const char *fmt,va_list ap);
#ifndef SSIZE_MAX
#define SSIZE_MAX INTPTR_MAX
#endif
#endif
