/*
Author: WaterRun
Date: 2027-01-02
File: inttypes.h
Description: Integer formatting macros for the IA64 legacy Microsoft C runtime.
*/
#ifndef YACA_IA64_INTTYPES_H
#define YACA_IA64_INTTYPES_H
#include <stdint.h>
#define PRId8 "d"
#define PRIi8 "i"
#define PRIu8 "u"
#define PRIx8 "x"
#define PRIX8 "X"
#define PRId16 "d"
#define PRIi16 "i"
#define PRIu16 "u"
#define PRIx16 "x"
#define PRIX16 "X"
#define PRId32 "d"
#define PRIi32 "i"
#define PRIu32 "u"
#define PRIx32 "x"
#define PRIX32 "X"
#define PRIo32 "o"
#define PRId64 "I64d"
#define PRIi64 "I64i"
#define PRIu64 "I64u"
#define PRIx64 "I64x"
#define PRIX64 "I64X"
#define PRIo64 "I64o"
#define PRIdMAX PRId64
#define PRIiMAX PRIi64
#define PRIuMAX PRIu64
#define PRIxMAX PRIx64
#define PRIdPTR PRId64
#define PRIiPTR PRIi64
#define PRIuPTR PRIu64
#define PRIxPTR PRIx64
#define SCNd64 "I64d"
#define SCNu64 "I64u"
#define SCNx64 "I64x"
#define SCNd32 "d"
#define SCNu32 "u"
#define SCNx32 "x"
typedef struct { intmax_t quot, rem; } imaxdiv_t;
static __inline intmax_t imaxabs(intmax_t n){return n<0?-n:n;}
static __inline imaxdiv_t imaxdiv(intmax_t n,intmax_t d){imaxdiv_t x={n/d,n%d};return x;}
#endif
