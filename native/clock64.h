/*
Author: WaterRun
Date: 2026-12-22
File: clock64.h
Description: Shared 64-bit calendar signatures for the stock Lua OS library and the Mbed TLS platform clock on i686.
*/

#ifndef YACA_CLOCK64_H
#define YACA_CLOCK64_H
#include <stdint.h>
#include <time.h>

/* Read Windows UTC wall time without narrowing through the 32-bit CRT.
 * @param out int64_t* Optional second destination for the same timestamp.
 * @return int64_t result Whole Unix seconds.
 * @effect Writes through out when supplied.
 */
int64_t yaca_now(int64_t *out);

/* Convert a Unix timestamp to a caller-owned UTC calendar, including weekday and day of year.
 * @param seconds const_int64_t* Unix seconds.
 * @param parts struct_tm* Destination calendar.
 * @return struct_tm* result Destination, or NULL outside the supported FILETIME range.
 * @effect Fills parts without sharing the CRT time buffer across workers.
 */
struct tm *mbedtls_platform_gmtime_r(const int64_t *seconds, struct tm *parts);

/* Convert an instant using the Windows time zone applicable to that date.
 * @param seconds const_int64_t* Unix seconds.
 * @param parts struct_tm* Destination calendar.
 * @return struct_tm* result Destination or NULL if no conversion is possible.
 * @effect Updates parts with local wall-clock fields.
 */
struct tm *yaca_localtime(const int64_t *seconds, struct tm *parts);

/* Normalize local calendar fields and convert back to Unix seconds.
 * @param parts struct_tm* Input local time and output normalized calendar.
 * @return int64_t result Unix seconds or -1 on invalid input.
 * @effect Replaces parts with the actual local fields represented by the result.
 */
int64_t yaca_mktime(struct tm *parts);

#ifdef YACA_LUA_CLOCK
/* This header is force-included for loslib.c alone with _TIME_BITS=64. */
#define time yaca_now
#define mktime yaca_mktime
/* Subtract as doubles to avoid overflowing signed epoch arithmetic.
 * @param a int64_t End time.
 * @param b int64_t Start time.
 * @return double result Signed elapsed seconds.
 */
#define difftime(a,b) ((double)(a) - (double)(b))
/* Use the wide UTC converter for the Lua OS library.
 * @param t const_int64_t* Unix seconds.
 * @param r struct_tm* Caller-owned calendar.
 * @return struct_tm* result Filled calendar or NULL on overflow.
 * @effect Updates r on success.
 */
#define l_gmtime(t,r) mbedtls_platform_gmtime_r((t),(r))
/* Use the current Windows zone to display a local timestamp.
 * @param t const_int64_t* Unix seconds.
 * @param r struct_tm* Caller-owned calendar.
 * @return struct_tm* result Filled calendar or NULL on conversion failure.
 * @effect Updates r on success.
 */
#define l_localtime(t,r) yaca_localtime((t),(r))
#else
#define MBEDTLS_PLATFORM_TIME_TYPE_MACRO int64_t
#define MBEDTLS_PLATFORM_TIME_MACRO yaca_now
#define MBEDTLS_PLATFORM_GMTIME_R_ALT
#endif
#endif
