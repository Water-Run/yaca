/*
Author: WaterRun
Date: 2027-01-02
File: strings.h
Description: Map POSIX case-insensitive string routines to the legacy Microsoft C runtime.
*/
#ifndef YACA_IA64_STRINGS_H
#define YACA_IA64_STRINGS_H
#include <string.h>
#define strcasecmp _stricmp
#define strncasecmp _strnicmp
#endif
