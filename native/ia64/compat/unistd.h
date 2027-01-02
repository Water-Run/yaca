/*
Author: WaterRun
Date: 2027-01-02
File: unistd.h
Description: Map the selected POSIX file and process interfaces to the IA64 legacy Microsoft CRT.
*/
#ifndef YACA_IA64_UNISTD_H
#define YACA_IA64_UNISTD_H
#include <io.h>
#include <direct.h>
#include <process.h>
#define getpid _getpid
/* Resize an open file through the Microsoft CRT.
 * @param fd int File descriptor.
 * @param len int64_t Requested byte length.
 * @return errno_t result Zero on success or a CRT error code.
 * @effect Changes file length.
 */
#define ftruncate(fd,len) _chsize_s(fd,len)
#define fseeko _fseeki64
#define ftello _ftelli64
#endif
