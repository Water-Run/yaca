#ifndef YACA_IA64_UNISTD_H
#define YACA_IA64_UNISTD_H
#include <io.h>
#include <direct.h>
#include <process.h>
#define getpid _getpid
#define ftruncate(fd,len) _chsize_s(fd,len)
#define fseeko _fseeki64
#define ftello _ftelli64
#endif
