/*
Author: WaterRun
Date: 2026-12-25
File: clock64.c
Description: Wide Unix seconds for Lua and TLS using FILETIME and runtime-selected Windows time zone conversions.
*/

#include "clock64.h"
#include <windows.h>
#include <string.h>

#define EPOCH_OFFSET 11644473600LL
#define SECOND_TICKS 10000000LL

/* Extract signed Unix seconds from a Windows timestamp.
 * @param value FILETIME Absolute instant or wall-clock fields interpreted as UTC.
 * @return int64_t result Seconds since 1970.
 */
static int64_t epoch(FILETIME value)
{
  ULARGE_INTEGER ticks;
  ticks.LowPart = value.dwLowDateTime;
  ticks.HighPart = value.dwHighDateTime;
  return (int64_t)(ticks.QuadPart / SECOND_TICKS) - EPOCH_OFFSET;
}

/* Read the system clock directly, including dates beyond the legacy CRT range.
 * @param out int64_t* Optional duplicate result.
 * @return int64_t result Whole seconds since 1970 UTC.
 * @effect Stores the timestamp in out when non-null.
 */
int64_t yaca_now(int64_t *out)
{
  FILETIME value;
  GetSystemTimeAsFileTime(&value);
  int64_t result = epoch(value);
  if (out) *out = result;
  return result;
}

/* Convert Unix seconds to a UTC calendar using checked FILETIME arithmetic.
 * @param seconds int64_t Timestamp to convert.
 * @param utc SYSTEMTIME* Destination in the Windows calendar.
 * @return BOOL result True when representable.
 * @effect Fills utc on success.
 */
static BOOL calendar(int64_t seconds, SYSTEMTIME *utc)
{
  if (seconds < -EPOCH_OFFSET || seconds > INT64_MAX / SECOND_TICKS - EPOCH_OFFSET) return FALSE;
  ULARGE_INTEGER ticks;
  ticks.QuadPart = (seconds + EPOCH_OFFSET) * SECOND_TICKS;
  FILETIME value = {ticks.LowPart, ticks.HighPart};
  return FileTimeToSystemTime(&value, utc) && utc->wYear >= 1900 && utc->wYear <= 9999;
}

/* Populate all fields used by strftime and Lua's date table.
 * @param wall const_SYSTEMTIME* Validated UTC or local clock reading.
 * @param parts struct_tm* Caller-owned result.
 * @return struct_tm* result Filled destination.
 * @effect Initializes every field including the zero-based Gregorian year day.
 */
static struct tm *calendar_fields(const SYSTEMTIME *wall, struct tm *parts)
{
  static const int start[] = {0,31,59,90,120,151,181,212,243,273,304,334};
  int y = wall->wYear;
  memset(parts, 0, sizeof(*parts));
  parts->tm_year = y - 1900;
  parts->tm_mon = wall->wMonth - 1;
  parts->tm_mday = wall->wDay;
  parts->tm_hour = wall->wHour;
  parts->tm_min = wall->wMinute;
  parts->tm_sec = wall->wSecond;
  parts->tm_wday = wall->wDayOfWeek;
  parts->tm_yday = start[parts->tm_mon] + wall->wDay - 1;
  if (wall->wMonth > 2 && y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)) parts->tm_yday++;
  return parts;
}

/* Supply the same thread-safe UTC conversion to TLS verification and Lua.
 * @param seconds const_int64_t* Epoch seconds.
 * @param parts struct_tm* Caller-owned buffer.
 * @return struct_tm* result Destination, or NULL on overflow.
 * @effect Stores the UTC fields in parts on success.
 */
struct tm *mbedtls_platform_gmtime_r(const int64_t *seconds, struct tm *parts)
{
  SYSTEMTIME utc;
  return calendar(*seconds, &utc) ? calendar_fields(&utc, parts) : NULL;
}

/* Windows time-zone conversions use the active system zone with a NULL first argument.
 * @param zone const_void* NULL for the current zone.
 * @param from const_SYSTEMTIME* Input in UTC or local time.
 * @param to SYSTEMTIME* Converted time.
 * @return BOOL result True on successful conversion.
 * @effect Writes to the output calendar.
 */
typedef BOOL (WINAPI *clock_convert_fn)(const void *zone, const SYSTEMTIME *from, SYSTEMTIME *to);

/* Locate the historical time-zone conversion first and fall back to the older API when necessary.
 * @param reverse int Nonzero for wall time to UTC.
 * @param from const_SYSTEMTIME* Validated input fields.
 * @param to SYSTEMTIME* Converted fields.
 * @return BOOL result True if the requested conversion succeeded.
 * @effect Updates to on success.
 */
static BOOL convert_zone(int reverse, const SYSTEMTIME *from, SYSTEMTIME *to)
{
  HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
  clock_convert_fn convert = (clock_convert_fn)(void *)GetProcAddress(kernel,
      reverse ? "TzSpecificLocalTimeToSystemTimeEx" : "SystemTimeToTzSpecificLocalTimeEx");
  if (convert && convert(NULL, from, to)) return TRUE;
  convert = (clock_convert_fn)(void *)GetProcAddress(kernel,
      reverse ? "TzSpecificLocalTimeToSystemTime" : "SystemTimeToTzSpecificLocalTime");
  return convert && convert(NULL, from, to);
}

/* Convert a wide epoch to local fields. Preserve CRT behavior for its ordinary input range.
 * @param seconds const_int64_t* Epoch seconds.
 * @param parts struct_tm* Caller-owned destination.
 * @return struct_tm* result Destination or NULL outside the supported calendar.
 * @effect Copies the computed fields to parts.
 */
struct tm *yaca_localtime(const int64_t *seconds, struct tm *parts)
{
  if (*seconds >= 0 && *seconds <= INT32_MAX) {
    time_t value = (time_t)*seconds;
    struct tm *local = localtime(&value);
    if (local) { *parts = *local; return parts; }
  }
  SYSTEMTIME utc, wall;
  if (!calendar(*seconds, &utc) || !convert_zone(0, &utc, &wall)) return NULL;
  calendar_fields(&wall, parts);
  /* Unknown daylight status is represented by an absent isdst field in Lua. */
  parts->tm_isdst = -1;
  return parts;
}

/* Normalize overflowing month, day and time fields before converting the local clock to UTC.
 * @param parts struct_tm* Input wall time and normalized output.
 * @return int64_t result Epoch seconds or -1 if conversion failed.
 * @effect Replaces parts with the calendar of the resolved instant on success.
 */
int64_t yaca_mktime(struct tm *parts)
{
  if (parts->tm_year >= 70 && parts->tm_year < 138) {
    struct tm copy = *parts;
    time_t result = mktime(&copy);
    if (result != (time_t)-1) { *parts = copy; return result; }
  }
  int64_t year = 1900LL + parts->tm_year + parts->tm_mon / 12;
  int month = parts->tm_mon % 12;
  if (month < 0) { month += 12; year--; }
  if (year < 1900 || year > 9999) return -1;
  SYSTEMTIME wall = {0}, utc;
  wall.wYear = (WORD)year;
  wall.wMonth = (WORD)(month + 1);
  wall.wDay = 1;
  FILETIME value;
  if (!SystemTimeToFileTime(&wall, &value)) return -1;
  int64_t seconds = epoch(value) + (parts->tm_mday - 1LL) * 86400 + parts->tm_hour * 3600LL
                    + parts->tm_min * 60LL + parts->tm_sec;
  if (!calendar(seconds, &wall)) return -1;
  if (!convert_zone(1, &wall, &utc)) {
    /* The earliest target has only UTC-to-local conversion. Resolve its offset iteratively. */
    int64_t guess = seconds;
    for (int i = 0; i < 3; i++) {
      if (!calendar(guess, &utc) || !convert_zone(0, &utc, &wall) || !SystemTimeToFileTime(&wall, &value)) return -1;
      int64_t delta = seconds - epoch(value);
      if (!delta) break;
      if (i == 2) return -1;
      guess += delta;
    }
  }
  if (!SystemTimeToFileTime(&utc, &value)) return -1;
  seconds = epoch(value);
  return yaca_localtime(&seconds, parts) ? seconds : -1;
}
