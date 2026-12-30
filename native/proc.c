/*
Author: WaterRun
Date: 2026-12-30
File: proc.c
Description: Starts child processes without a console window, streams their merged stdout/stderr to Lua as events and terminates whole process trees through job objects.
*/

#include "yaca.h"
#include <tlhelp32.h>
#include <winternl.h>

#include <stdlib.h>
#include <string.h>

#define PROC_SLOTS 32
#define PROC_CHUNK 65536
/* Output streamed as it arrives, and the most recent output kept once that is used up. */
#define PROC_HEAD (2u * 1024 * 1024)
#define PROC_TAIL (2u * 1024 * 1024)
/* Longest time a partly filled block waits for more output, in milliseconds. */
#define PROC_LATENCY 30u
/* Size in characters of the console that a command has without a window. */
#define CONSOLE_COLUMNS 200
#define CONSOLE_ROWS 300
/* Folders and shares that can have a drive letter at the same time. */
#define LETTERS 32
/* Longest folder name that still leaves room below it for the working directory of a program. */
#define LETTER_ROOT 200
#ifndef FILE_FLAG_FIRST_PIPE_INSTANCE
#define FILE_FLAG_FIRST_PIPE_INSTANCE 0x00080000
#endif

/* @struct proc_slot State of one running child process.
 * @field used int Non-zero while the slot is owned by a running process.
 * @field id int Public handle id reported to Lua.
 * @field process HANDLE Child process handle.
 * @field pid DWORD System identifier of the owned child, used only with the matching handle.
 * @field job HANDLE Job object containing the child tree, or NULL when assignment failed.
 * @field output HANDLE Overlapped read end of the merged output pipe.
 * @field ready HANDLE Manual-reset event signalled when the pending pipe read completes.
 * @field input HANDLE Non-inheritable writer owned only by an interactive local terminal.
 * @field cancelled LONG 1 for job cancellation, 2 for best-effort cancellation without a job.
 */
typedef struct proc_slot {
  int used;
  int id;
  HANDLE process;
  DWORD pid;
  HANDLE job;
  HANDLE output;
  HANDLE ready;
  HANDLE input;
  LONG cancelled;
} proc_slot;

/* @struct proc_stream Output accounting owned by one reader thread.
 * @field id int Public handle id used in events.
 * @field head DWORD Bytes that may still be delivered as they arrive.
 * @field keep int Nonzero to retain the latest output after the head, zero for an interactive terminal.
 * @field ring char* Circular buffer of PROC_TAIL bytes, NULL until the head is used up.
 * @field at DWORD Next write position in the ring.
 * @field held DWORD Valid bytes in the ring.
 * @field dropped long_long Bytes that fell out between the head and the ring.
 */
typedef struct proc_stream {
  int id;
  DWORD head;
  int keep;
  char *ring;
  DWORD at;
  DWORD held;
  long long dropped;
} proc_stream;

/* @struct folder_letter Drive letter that stands for a folder until this process ends.
 * @field name WCHAR[4] Letter and colon.
 * @field root WCHAR[MAX_PATH] Server and share, or a folder of a local drive, without a backslash at the end.
 */
typedef struct folder_letter {
  WCHAR name[4];
  WCHAR root[MAX_PATH];
} folder_letter;

static folder_letter g_letters[LETTERS];
static int g_letter_count;
static proc_slot g_slots[PROC_SLOTS];
static CRITICAL_SECTION g_proc_lock;
static int g_proc_lock_ready;
static int g_next_proc_id = 1;

/* Initializes the slot lock on first use.
 * @param none No arguments.
 * @return void result The lock is ready afterwards.
 */
static void proc_lock_init(void)
{
  if (!g_proc_lock_ready) {
    InitializeCriticalSection(&g_proc_lock);
    g_proc_lock_ready = 1;
  }
}

/* Take the letters back when the program ends.
 * @param none No arguments.
 * @return void result No return value.
 * @effect Removes only the definitions made by this process.
 */
static void leave_letters(void)
{
  while (g_letter_count > 0) {
    folder_letter *drive = &g_letters[--g_letter_count];
    DefineDosDeviceW(DDD_REMOVE_DEFINITION | DDD_EXACT_MATCH_ON_REMOVE | DDD_NO_BROADCAST_SYSTEM, drive->name, drive->root);
  }
}

/* Tell whether a drive letter stands for one folder and nothing else.
 * @param drive const_folder_letter* Letter and folder.
 * @return int result Nonzero while the definition holds and hides no other one. Several programs can define the same letter
 *         for the same folder; each takes back its own.
 */
static int letter_holds(const folder_letter *drive)
{
  WCHAR targets[4 * MAX_PATH];
  int remote = drive->root[0] == L'\\', prefix = remote ? 8 : 4;
  if (!QueryDosDeviceW(drive->name, targets, 4 * MAX_PATH)) return 0;
  for (const WCHAR *target = targets; *target; target += lstrlenW(target) + 1) {
    if (wcsncmp(target, remote ? L"\\??\\UNC\\" : L"\\??\\", prefix) ||
        lstrcmpiW(target + prefix, drive->root + (remote ? 2 : 0))) return 0;
  }
  return 1;
}

/* Find the part of a working directory that a drive letter has to replace.
 * @param directory const_WCHAR* Absolute directory with backslashes.
 * @param plain int Nonzero for an interpreter that takes a bracket in a folder name for a pattern, as PowerShell does.
 * @return size_t length Characters of that part, or 0 when the program can work in the folder as it is: the share of a network
 *         folder, the last name with a bracket, or as much of a path as makes the rest short enough for Windows.
 */
static size_t letter_part(const WCHAR *directory, int plain)
{
  size_t part = 0, end = 0;
  if (directory[0] == L'\\' && directory[1] == L'\\') {
    if (directory[2] == L'?' || directory[2] == L'.') return 0;
    part = 2;
    while (directory[part] && directory[part] != L'\\') part++;
    if (directory[part]) part++;
    while (directory[part] && directory[part] != L'\\') part++;
  } else if (!directory[0] || directory[1] != L':' || directory[2] != L'\\') return 0;
  if (plain) {
    for (size_t i = 0; directory[i]; i++) if (directory[i] == L'[' || directory[i] == L']') end = i;
    while (end && directory[end] && directory[end] != L'\\') end++;
    if (end > part) part = end;
  }
  if (wcslen(directory) - part >= LETTER_ROOT + 40) {
    for (size_t i = part + 1; directory[i] && i < LETTER_ROOT; i++) if (directory[i] == L'\\' && i > 2) end = i;
    if (end > part) part = end;
  }
  return part;
}

/* Give a folder a drive letter as a working directory where a program cannot work in it otherwise. cmd.exe leaves a network
 * folder for the Windows folder and PowerShell one with a bracket in its name for its own, and both run the command there.
 * @param directory const_WCHAR* Absolute directory with backslashes.
 * @param plain int Nonzero when brackets in the name need a letter, too.
 * @param mapped WCHAR** Receives the same directory below a drive letter, or NULL when it needs none.
 * @param part size_t* Receives how much of the directory the letter stands for.
 * @return DWORD result Zero, or a Windows error when no letter is free.
 * @effect Defines a letter for this logon session, which stays until this process ends, so that programs left running by a
 *         command keep their folder. Uses a definition of its own again. Skips letters that Windows restores by itself.
 * @ownership The caller frees the result.
 */
static DWORD map_folder(const WCHAR *directory, int plain, WCHAR **mapped, size_t *part)
{
  size_t root = *part = letter_part(directory, plain);
  *mapped = NULL;
  if (!root) return ERROR_SUCCESS;
  if (root >= MAX_PATH) return ERROR_FILENAME_EXCED_RANGE;
  folder_letter wanted, *found = NULL;
  memcpy(wanted.root, directory, root * sizeof(WCHAR));
  wanted.root[root] = 0;
  for (int i = 0; i < g_letter_count && !found; i++) {
    if (!lstrcmpiW(g_letters[i].root, wanted.root) && letter_holds(&g_letters[i])) found = &g_letters[i];
  }
  for (WCHAR letter = L'Z'; !found && letter >= L'D'; letter--) {
    WCHAR key[16], current[MAX_PATH];
    HKEY network;
    if (g_letter_count == LETTERS) return ERROR_TOO_MANY_NAMES;
    wsprintfW(wanted.name, L"%c:", letter);
    /* A letter for the same folder comes from another yaca, or from one that was ended by force. */
    if (!letter_holds(&wanted) &&
        (QueryDosDeviceW(wanted.name, current, MAX_PATH) || GetLastError() != ERROR_FILE_NOT_FOUND)) continue;
    /* The letter of a network drive that is not connected yet. */
    wsprintfW(key, L"Network\\%c", letter);
    if (RegOpenKeyExW(HKEY_CURRENT_USER, key, 0, KEY_QUERY_VALUE, &network) == ERROR_SUCCESS) {
      RegCloseKey(network);
      continue;
    }
    if (!DefineDosDeviceW(DDD_NO_BROADCAST_SYSTEM, wanted.name, wanted.root)) return GetLastError();
    if (!g_letter_count) atexit(leave_letters);
    g_letters[g_letter_count++] = wanted;
    /* Another program may have taken the same letter in the same moment. */
    if (letter_holds(&wanted)) found = &g_letters[g_letter_count - 1];
  }
  if (!found) return ERROR_ALREADY_ASSIGNED;
  size_t rest = wcslen(directory + root);
  WCHAR *result = malloc((rest + 4) * sizeof(WCHAR));
  if (!result) return ERROR_OUTOFMEMORY;
  wsprintfW(result, L"%s", found->name);
  wcscpy(result + 2, rest ? directory + root : L"\\");
  *mapped = result;
  return ERROR_SUCCESS;
}

/* Opens a symbolic link of the object manager, as NtOpenSymbolicLinkObject does.
 * @param link HANDLE* Receives the link.
 * @param access ACCESS_MASK Wanted rights.
 * @param object OBJECT_ATTRIBUTES* Name of the link.
 * @return NTSTATUS result Negative on failure.
 * @ownership The caller closes the link.
 */
typedef NTSTATUS (NTAPI *open_link_fn)(HANDLE *link, ACCESS_MASK access, OBJECT_ATTRIBUTES *object);

/* Reads the target of a symbolic link, as NtQuerySymbolicLinkObject does.
 * @param link HANDLE Open link.
 * @param target UNICODE_STRING* Buffer that receives the target without a zero at the end.
 * @param length ULONG* Receives the bytes needed, or NULL.
 * @return NTSTATUS result Negative on failure.
 */
typedef NTSTATUS (NTAPI *read_link_fn)(HANDLE link, UNICODE_STRING *target, ULONG *length);

/* Look up what a drive letter means in the logon session of the user's ordinary programs.
 * @param session const_LUID* Identifier of that session.
 * @param drive folder_letter* Letter to look up. Receives the share.
 * @return int result Nonzero when the letter stands for a share there.
 */
static int session_share(const LUID *session, folder_letter *drive)
{
  HMODULE nt = GetModuleHandleW(L"ntdll.dll");
  open_link_fn open_link = (open_link_fn)(void *)GetProcAddress(nt, "NtOpenSymbolicLinkObject");
  read_link_fn read_link = (read_link_fn)(void *)GetProcAddress(nt, "NtQuerySymbolicLinkObject");
  WCHAR path[80], target[MAX_PATH];
  UNICODE_STRING name, value;
  OBJECT_ATTRIBUTES object;
  HANDLE link = NULL;
  if (!open_link || !read_link) return 0;
  wsprintfW(path, L"\\Sessions\\0\\DosDevices\\%08x-%08x\\%s", session->HighPart, session->LowPart, drive->name);
  name.Buffer = path;
  name.Length = (USHORT)(wcslen(path) * sizeof(WCHAR));
  name.MaximumLength = name.Length + sizeof(WCHAR);
  InitializeObjectAttributes(&object, &name, OBJ_CASE_INSENSITIVE, NULL, NULL);
  if (open_link(&link, 1 /* SYMBOLIC_LINK_QUERY */, &object) < 0) return 0;
  value.Buffer = target;
  value.Length = 0;
  value.MaximumLength = sizeof(target) - sizeof(WCHAR);
  NTSTATUS status = read_link(link, &value, NULL);
  CloseHandle(link);
  if (status < 0) return 0;
  target[value.Length / sizeof(WCHAR)] = 0;
  return yaca_share_name(target, drive->root);
}

/* Look up the share of a network drive that Windows connects at every logon.
 * @param drive folder_letter* Letter to look up. Receives the share.
 * @return int result Nonzero when the user has such a drive, also while its server is away.
 */
static int lasting_share(folder_letter *drive)
{
  WCHAR key[16];
  DWORD type = 0, bytes = sizeof(drive->root) - sizeof(WCHAR);
  HKEY network;
  wsprintfW(key, L"Network\\%c", drive->name[0]);
  if (RegOpenKeyExW(HKEY_CURRENT_USER, key, 0, KEY_QUERY_VALUE, &network) != ERROR_SUCCESS) return 0;
  LONG code = RegQueryValueExW(network, L"RemotePath", NULL, &type, (BYTE *)drive->root, &bytes);
  RegCloseKey(network);
  if (code != ERROR_SUCCESS || type != REG_SZ) return 0;
  drive->root[bytes / sizeof(WCHAR)] = 0;
  return drive->root[0] == L'\\' && drive->root[1] == L'\\' && wcschr(drive->root + 2, L'\\') != NULL;
}

/* Lua: proc_network_drives() gives a program with administrator rights the network drives of its user. Windows keeps the
 * letters per logon session, and the elevated programs of a user have a session of their own, in which they are missing.
 * @param L lua_State* Lua state without arguments.
 * @return int result Number of letters added, 0 without such a second session.
 * @effect Defines the letters for the elevated session until this process ends. Leaves letters alone that exist there.
 */
static int l_proc_network_drives(lua_State *L)
{
  HANDLE token;
  DWORD kind = 0, size;
  TOKEN_STATISTICS ordinary;
  int known = 0, added = 0;
  if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
    TOKEN_LINKED_TOKEN linked;
    if (!GetTokenInformation(token, TokenElevationType, &kind, sizeof(kind), &size)) kind = 0;
    if (kind == TokenElevationTypeFull && GetTokenInformation(token, TokenLinkedToken, &linked, sizeof(linked), &size)) {
      known = GetTokenInformation(linked.LinkedToken, TokenStatistics, &ordinary, sizeof(ordinary), &size);
      CloseHandle(linked.LinkedToken);
    }
    CloseHandle(token);
  }
  for (WCHAR letter = L'A'; kind == TokenElevationTypeFull && letter <= L'Z' && g_letter_count < LETTERS; letter++) {
    folder_letter drive;
    WCHAR current[MAX_PATH];
    wsprintfW(drive.name, L"%c:", letter);
    if (!(known && session_share(&ordinary.AuthenticationId, &drive)) && !lasting_share(&drive)) continue;
    /* A letter with the same meaning comes from another yaca, which takes it back when it ends. */
    if (!letter_holds(&drive) &&
        (QueryDosDeviceW(drive.name, current, MAX_PATH) || GetLastError() != ERROR_FILE_NOT_FOUND)) continue;
    if (!DefineDosDeviceW(DDD_NO_BROADCAST_SYSTEM, drive.name, drive.root)) continue;
    if (!g_letter_count) atexit(leave_letters);
    g_letters[g_letter_count++] = drive;
    added++;
  }
  lua_pushinteger(L, added);
  return 1;
}

/* Create the merged output pipe with an overlapped reader, so waiting for output needs no polling.
 * @param reader HANDLE* Receives the private, non-inheritable read end.
 * @param writer HANDLE* Receives the write end passed to the child.
 * @param inherit SECURITY_ATTRIBUTES* Attributes that make the write end inheritable.
 * @return DWORD result Zero on success, otherwise a Windows error with both handles closed.
 * @effect Creates one uniquely named, single-instance pipe that only this process connects to.
 * @ownership The caller closes both handles on success.
 */
static DWORD output_pipe(HANDLE *reader, HANDLE *writer, SECURITY_ATTRIBUTES *inherit)
{
  static LONG sequence;
  WCHAR name[64];
  wsprintfW(name, L"\\\\.\\pipe\\yaca-%08lx-%08lx", GetCurrentProcessId(), (DWORD)InterlockedIncrement(&sequence));
  *reader = CreateNamedPipeW(name, PIPE_ACCESS_INBOUND | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
                             PIPE_TYPE_BYTE | PIPE_WAIT, 1, PROC_CHUNK, PROC_CHUNK, 0, NULL);
  if (*reader == INVALID_HANDLE_VALUE) return GetLastError();
  *writer = CreateFileW(name, GENERIC_WRITE | FILE_READ_ATTRIBUTES, 0, inherit, OPEN_EXISTING, 0, NULL);
  if (*writer != INVALID_HANDLE_VALUE) return ERROR_SUCCESS;
  DWORD code = GetLastError();
  CloseHandle(*reader);
  return code ? code : ERROR_BROKEN_PIPE;
}

/* Keep the most recent output after the streamed head is used up.
 * @param stream proc_stream* Accounting of the current child.
 * @param data const_char* Output bytes.
 * @param size DWORD Number of bytes, at most PROC_CHUNK.
 * @return void result Overwrites the oldest bytes and counts them as dropped.
 * @effect Allocates the ring on first use. Without memory every byte counts as dropped.
 */
static void keep_tail(proc_stream *stream, const char *data, DWORD size)
{
  if (!stream->ring) stream->ring = malloc(PROC_TAIL);
  if (!stream->ring) {
    stream->dropped += size;
    return;
  }
  DWORD first = min(size, PROC_TAIL - stream->at);
  memcpy(stream->ring + stream->at, data, first);
  memcpy(stream->ring, data + first, size - first);
  stream->at = (stream->at + size) % PROC_TAIL;
  DWORD lost = size > PROC_TAIL - stream->held ? size - (PROC_TAIL - stream->held) : 0;
  stream->dropped += lost;
  stream->held += size - lost;
}

/* Hand one block to Lua while the head lasts, then retain it for the end of the output.
 * @param stream proc_stream* Accounting of the current child.
 * @param data const_char* Output bytes.
 * @param size DWORD Number of bytes, zero for no work.
 * @return int result Nonzero when an interactive terminal has just used its whole allowance.
 * @effect Queues a "data" event or updates the retained tail.
 */
static int deliver_output(proc_stream *stream, const char *data, DWORD size)
{
  DWORD accepted = min(size, stream->head);
  if (accepted) {
    yaca_event_push("proc", stream->id, "data", 0, data, accepted);
    stream->head -= accepted;
    if (!stream->head && !stream->keep) return 1;
  }
  if (size > accepted && stream->keep) keep_tail(stream, data + accepted, size - accepted);
  return 0;
}

/* Deliver the retained end of a long output, preceded by the number of bytes left out.
 * @param stream proc_stream* Accounting of a child whose pipe has been drained.
 * @return void result Queues an optional "omitted" event and up to two "data" events.
 * @ownership Releases the ring.
 */
static void deliver_tail(proc_stream *stream)
{
  if (stream->dropped) yaca_event_push("proc", stream->id, "omitted", stream->dropped, NULL, 0);
  if (stream->held) {
    DWORD start = (stream->at + PROC_TAIL - stream->held) % PROC_TAIL;
    DWORD first = min(stream->held, PROC_TAIL - start);
    yaca_event_push("proc", stream->id, "data", 0, stream->ring + start, first);
    if (stream->held > first) yaca_event_push("proc", stream->id, "data", 0, stream->ring, stream->held - first);
  }
  free(stream->ring);
}

/* Choose what happens to the processes of a job when its last handle closes and when one of them crashes.
 * @param job HANDLE Job object or NULL.
 * @param end int Nonzero while a command runs: its processes end with the job, which also covers a forced end of yaca, and
 *        a crash ends a process at once. The window in which Windows reports it would keep the command until somebody
 *        closes that window. Zero to let them run on as usual, as a window opened by a finished command must.
 * @return void result No return value.
 * @effect Replaces the limits of the job. Windows 2000 does not know the first one and keeps the processes.
 */
static void job_ends_children(HANDLE job, int end)
{
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits;
  if (!job) return;
  memset(&limits, 0, sizeof(limits));
  limits.BasicLimitInformation.LimitFlags = end ? JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION | JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE : 0;
  if (SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof(limits)) || !end) return;
  limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
  SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof(limits));
}

/* Start a suspended child inside a job of its own.
 * @param command WCHAR* Writable command line.
 * @param directory const_WCHAR* Working directory or NULL.
 * @param startup STARTUPINFOW* Handles and window state of the child.
 * @param info PROCESS_INFORMATION* Receives the handles of the child.
 * @param job HANDLE* Receives the job, or NULL when Windows allows none.
 * @return BOOL result Zero with GetLastError() set when the child cannot be started.
 * @effect Before Windows 8 a process that already belongs to a job, such as one started by the task scheduler, cannot join
 *         another. The child, which has not run yet, is then replaced by one that leaves the outer job, if that job permits it.
 *         A child without a job inherits an error mode in which a crash ends it without a window.
 * @ownership The caller closes both process handles and the job.
 */
static BOOL start_in_job(WCHAR *command, const WCHAR *directory, STARTUPINFOW *startup, PROCESS_INFORMATION *info, HANDLE *job)
{
  static LONG leave; /* 0 join directly, 1 leave the outer job first, 2 no job possible */
  const DWORD flags = CREATE_NO_WINDOW | CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT;
  *job = NULL;
  for (LONG mode = leave;; mode++) {
    UINT errors = mode == 2 ? SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX | SEM_NOGPFAULTERRORBOX) : 0;
    BOOL started = CreateProcessW(NULL, command, NULL, NULL, TRUE, flags | (mode == 1 ? CREATE_BREAKAWAY_FROM_JOB : 0),
                                  NULL, directory, startup, info);
    DWORD code = GetLastError();
    if (mode == 2) SetErrorMode(errors);
    if (!started) {
      if (mode == 1 && code == ERROR_ACCESS_DENIED) continue;
      SetLastError(code);
      return FALSE;
    }
    HANDLE own = mode == 2 ? NULL : CreateJobObjectW(NULL, NULL);
    if (mode == 2 || (own && AssignProcessToJobObject(own, info->hProcess))) {
      *job = own;
      InterlockedExchange(&leave, mode);
      return TRUE;
    }
    if (own) CloseHandle(own);
    TerminateProcess(info->hProcess, 1);
    CloseHandle(info->hThread);
    CloseHandle(info->hProcess);
  }
}

/* Drain the direct child's output. An inherited writer in another process must not hold Stop open.
 * @param parameter LPVOID Pointer to the proc_slot owned by this thread.
 * @return DWORD result Always 0.
 * @effect Reads until every writer has closed or the child has exited, then takes what was buffered at
 * exit. Streams the first PROC_HEAD bytes and keeps the last PROC_TAIL bytes of a longer output.
 * An interactive child is stopped at 4 MiB instead.
 * @ownership Closes the output, event, process and optional job handles before releasing the slot.
 */
static DWORD WINAPI proc_reader(LPVOID parameter)
{
  proc_slot *slot = (proc_slot *)parameter;
  char *buffer = malloc(PROC_CHUNK);
  proc_stream stream = { slot->id, slot->input ? PROC_HEAD + PROC_TAIL : PROC_HEAD, slot->input == NULL, NULL, 0, 0, 0 };
  DWORD exit_code = 0, filled = 0, sent = 0, since = 0;
  int id = slot->id, pending = 0;
  OVERLAPPED wait;
  HANDLE signals[2] = { slot->process, slot->ready };
  memset(&wait, 0, sizeof(wait));
  wait.hEvent = slot->ready;
  if (!buffer) TerminateProcess(slot->process, 1);
  while (buffer) {
    DWORD got = 0;
    if (!pending) {
      if (filled == PROC_CHUNK || filled == sent) filled = sent = 0;
      if (!ReadFile(slot->output, buffer + filled, PROC_CHUNK - filled, NULL, &wait) &&
          GetLastError() != ERROR_IO_PENDING) break;
      pending = 1;
    }
    DWORD waited = filled > sent ? GetTickCount() - since : 0;
    DWORD state = WaitForMultipleObjects(2, signals, FALSE,
        filled > sent ? (waited < PROC_LATENCY ? PROC_LATENCY - waited : 0) : INFINITE);
    int exited = state == WAIT_OBJECT_0;
    if (state != WAIT_TIMEOUT) {
      if (exited) CancelIo(slot->output);
      int complete = GetOverlappedResult(slot->output, &wait, &got, exited) != 0;
      pending = 0;
      if (complete && got) {
        if (filled == sent) since = GetTickCount();
        filled += got;
      }
      if (!complete && !exited) break;
    }
    if (exited || state == WAIT_TIMEOUT || filled == PROC_CHUNK) {
      DWORD size = filled - sent;
      if (deliver_output(&stream, buffer + sent, size) && !exited) {
        yaca_event_push("proc", id, "limit", 0, NULL, 0);
        if (!slot->job || !TerminateJobObject(slot->job, 1)) TerminateProcess(slot->process, 1);
      }
      sent = filled;
    }
    if (!exited) continue;
    /* Take only what the child left in the pipe. Another process may still hold a writer. */
    DWORD tail = 0;
    if (!PeekNamedPipe(slot->output, NULL, 0, NULL, &tail, NULL)) tail = 0;
    while (tail) {
      got = 0;
      if (!ReadFile(slot->output, buffer, min(tail, PROC_CHUNK), NULL, &wait) && GetLastError() != ERROR_IO_PENDING) break;
      if (!GetOverlappedResult(slot->output, &wait, &got, TRUE) || !got) break;
      deliver_output(&stream, buffer, got);
      tail -= min(got, tail);
    }
    filled = sent = 0;
    break;
  }
  if (pending) {
    DWORD got = 0;
    CancelIo(slot->output);
    if (GetOverlappedResult(slot->output, &wait, &got, TRUE)) filled += got;
  }
  if (buffer && filled > sent) deliver_output(&stream, buffer + sent, filled - sent);
  free(buffer);
  deliver_tail(&stream);
  WaitForSingleObject(slot->process, INFINITE);
  GetExitCodeProcess(slot->process, &exit_code);
  EnterCriticalSection(&g_proc_lock);
  const char *notice = slot->cancelled == 2 ? "cancelled-tree" : slot->cancelled ? "cancelled" : NULL;
  yaca_event_push("proc", id, "exit", (long long)(int)exit_code, notice, notice ? strlen(notice) : 0);
  CloseHandle(slot->output);
  CloseHandle(slot->ready);
  if (slot->input) CloseHandle(slot->input);
  CloseHandle(slot->process);
  job_ends_children(slot->job, 0);
  if (slot->job != NULL) CloseHandle(slot->job);
  memset(slot, 0, sizeof(*slot));
  LeaveCriticalSection(&g_proc_lock);
  return 0;
}

/* @struct script_input Single-use pipe owned by a script sender thread.
 * @field pipe HANDLE Non-inheritable write end.
 * @field bytes DWORD Valid source length.
 * @field data char[] Owned UTF-8 source bytes copied from the Lua state.
 */
typedef struct script_input {
  HANDLE pipe;
  DWORD bytes;
  char data[];
} script_input;

/* Transfer an editor snapshot to a private worker without a disk file or command-line quoting.
 * @param parameter LPVOID Owned script_input allocated by the UI thread.
 * @return DWORD result Zero after EOF or child cancellation.
 * @ownership Closes the writer and releases the source copy even after a broken pipe.
 */
static DWORD WINAPI send_script(LPVOID parameter)
{
  script_input *input = parameter;
  yaca_write_all(input->pipe, input->data, input->bytes);
  CloseHandle(input->pipe);
  free(input);
  return 0;
}

/* Lua: proc_start(command_line, cwd, source?, interactive?, plain?) starts a hidden child with merged output.
 * Events are "data", an optional "omitted" with a byte count before the retained end, and "exit".
 * @param L lua_State* Command, working directory, optional script, a persistent local terminal flag and whether the program
 *        fails in a folder with a bracket in its name.
 * @return int result 1 on success (yaca process id), 3 when the program sees its folder below a drive letter (id, letter and
 *         colon, folder that the letter stands for), or 2 on failure (nil, message).
 * @effect Starts a process, a reader thread and, for scripts, a bounded asynchronous input writer.
 * @error Raises on an oversized source or invalid arguments.
 */
static int l_proc_start(lua_State *L)
{
  size_t input_bytes = 0;
  const char *input = luaL_optlstring(L, 3, NULL, &input_bytes);
  int interactive = lua_toboolean(L, 4);
  luaL_argcheck(L, !interactive || !input, 4, "interactive input cannot include a script");
  luaL_argcheck(L, input_bytes <= 2 * 1024 * 1024, 3, "script exceeds 2 MiB");
  HANDLE sender = NULL;
  WCHAR *directory;
  WCHAR *command = yaca_check_wide_pair(L, 1, 2, &directory);
  SECURITY_ATTRIBUTES inherit;
  STARTUPINFOW startup;
  PROCESS_INFORMATION info;
  HANDLE read_end = NULL, write_end = NULL, null_input;
  HANDLE ready = CreateEventW(NULL, TRUE, FALSE, NULL);
  HANDLE job;
  HANDLE thread;
  proc_slot *slot = NULL;
  int index;
  DWORD code;
  WCHAR *mapped, letter;
  size_t part;
  proc_lock_init();
  code = map_folder(directory, lua_toboolean(L, 5), &mapped, &part);
  if (code) {
    if (ready) CloseHandle(ready);
    free(command);
    free(directory);
    return yaca_push_win_error(L, "drive letter for the folder", code);
  }
  letter = mapped ? mapped[0] : 0;
  if (mapped) {
    yaca_push_wide(L, directory, (int)part);
    free(directory);
    directory = mapped;
  }
  inherit.nLength = sizeof(inherit);
  inherit.lpSecurityDescriptor = NULL;
  inherit.bInheritHandle = TRUE;
  code = ready ? output_pipe(&read_end, &write_end, &inherit) : GetLastError();
  if (code) {
    if (ready) CloseHandle(ready);
    free(command);
    free(directory);
    return yaca_push_win_error(L, "pipe", code);
  }
  null_input = INVALID_HANDLE_VALUE;
  if (input || interactive) {
    HANDLE reader = NULL;
    if (CreatePipe(&reader, &sender, &inherit, PROC_CHUNK)) {
      if (SetHandleInformation(sender, HANDLE_FLAG_INHERIT, 0)) null_input = reader;
      else { CloseHandle(reader); CloseHandle(sender); sender = NULL; }
    }
  } else null_input = CreateFileW(L"NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &inherit,
                                   OPEN_EXISTING, 0, NULL);
  if (null_input == INVALID_HANDLE_VALUE) {
    code = GetLastError();
    CloseHandle(ready);
    CloseHandle(read_end);
    CloseHandle(write_end);
    free(command);
    free(directory);
    return yaca_push_win_error(L, "prepare child handles", code);
  }
  memset(&startup, 0, sizeof(startup));
  startup.cb = sizeof(startup);
  startup.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
  startup.wShowWindow = SW_HIDE;
  startup.hStdInput = null_input;
  startup.hStdOutput = write_end;
  startup.hStdError = write_end;
  if (!interactive) {
    /* A console program still measures the console that nobody sees. PowerShell cuts tables to its width, and before
     * version 3.0 it breaks every line there, in the middle of words and numbers. */
    startup.dwFlags |= STARTF_USECOUNTCHARS;
    startup.dwXCountChars = CONSOLE_COLUMNS;
    startup.dwYCountChars = CONSOLE_ROWS;
  }
  memset(&info, 0, sizeof(info));
  if (!start_in_job(command, directory[0] ? directory : NULL, &startup, &info, &job)) {
    code = GetLastError();
    CloseHandle(ready);
    CloseHandle(read_end);
    CloseHandle(write_end);
    CloseHandle(null_input);
    if (sender) CloseHandle(sender);
    free(command);
    free(directory);
    return yaca_push_win_error(L, "start process", code);
  }
  free(command);
  free(directory);
  CloseHandle(write_end);
  CloseHandle(null_input);
  if (sender && !interactive) {
    script_input *pending = malloc(sizeof(*pending) + input_bytes);
    HANDLE writer = NULL;
    if (pending) {
      pending->pipe = sender;
      pending->bytes = (DWORD)input_bytes;
      memcpy(pending->data, input, input_bytes);
      writer = CreateThread(NULL, 0, send_script, pending, 0, NULL);
    }
    if (!writer) {
      code = pending ? GetLastError() : ERROR_OUTOFMEMORY;
      free(pending);
      CloseHandle(sender);
      CloseHandle(ready);
      CloseHandle(read_end);
      TerminateProcess(info.hProcess, 1);
      CloseHandle(info.hThread);
      CloseHandle(info.hProcess);
      if (job != NULL) CloseHandle(job);
      return yaca_push_win_error(L, "script input", code);
    }
    CloseHandle(writer);
  }
  /* Without a job Stop checks the live descendants. */
  job_ends_children(job, 1);
  EnterCriticalSection(&g_proc_lock);
  for (index = 0; index < PROC_SLOTS; index++) {
    if (!g_slots[index].used) {
      slot = &g_slots[index];
      slot->used = 1;
      slot->id = g_next_proc_id++;
      slot->process = info.hProcess;
      slot->pid = info.dwProcessId;
      slot->job = job;
      slot->output = read_end;
      slot->ready = ready;
      slot->input = interactive ? sender : NULL;
      slot->cancelled = 0;
      break;
    }
  }
  LeaveCriticalSection(&g_proc_lock);
  if (slot == NULL) {
    if (interactive && sender) CloseHandle(sender);
    TerminateProcess(info.hProcess, 1);
    CloseHandle(info.hThread);
    CloseHandle(info.hProcess);
    CloseHandle(ready);
    CloseHandle(read_end);
    if (job != NULL) CloseHandle(job);
    lua_pushnil(L);
    lua_pushliteral(L, "too many running processes");
    return 2;
  }
  lua_pushinteger(L, slot->id);
  EnterCriticalSection(&g_proc_lock);
  thread = CreateThread(NULL, 0, proc_reader, slot, 0, NULL);
  if (thread == NULL) {
    code = GetLastError();
    TerminateProcess(info.hProcess, 1);
    CloseHandle(info.hThread);
    CloseHandle(slot->output);
    CloseHandle(slot->ready);
    if (slot->input) CloseHandle(slot->input);
    CloseHandle(slot->process);
    if (slot->job != NULL) CloseHandle(slot->job);
    memset(slot, 0, sizeof(*slot));
    LeaveCriticalSection(&g_proc_lock);
    return yaca_push_win_error(L, "reader thread", code);
  }
  CloseHandle(thread);
  if (ResumeThread(info.hThread) == (DWORD)-1) {
    code = GetLastError();
    TerminateProcess(info.hProcess, 1);
    CloseHandle(info.hThread);
    /* The reader owns the process, pipe and job; it releases them on exit. */
    LeaveCriticalSection(&g_proc_lock);
    return yaca_push_win_error(L, "resume process", code);
  }
  CloseHandle(info.hThread);
  LeaveCriticalSection(&g_proc_lock);
  if (!letter) return 1;
  lua_pushfstring(L, "%c:", (int)letter);
  lua_pushvalue(L, -3);
  return 3;
}

/* Collect a bounded tree before stopping its root on systems without nested jobs.
 * @param slot proc_slot* Live child owned by this process, protected by g_proc_lock.
 * @return BOOL result TRUE if termination of the direct child succeeded.
 * @effect Requests termination only for the owned process and observed live descendants.
 * Inaccessible or newly spawned descendants can survive. The caller reports this limitation.
 * @ownership Retains the original handle in the slot and closes all acquired handles.
 */
static BOOL stop_without_job(proc_slot *slot)
{
  HANDLE handles[256], snapshot;
  DWORD ids[256], count = 1;
  FILETIME created[256], ended, kernel, user, cutoff;
  PROCESSENTRY32W entry;
  if (WaitForSingleObject(slot->process, 0) != WAIT_TIMEOUT) return FALSE;
  handles[0] = slot->process;
  ids[0] = slot->pid;
  if (!GetProcessTimes(handles[0], &created[0], &ended, &kernel, &user))
    return TerminateProcess(handles[0], 1);
  GetSystemTimeAsFileTime(&cutoff);
  snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot != INVALID_HANDLE_VALUE) {
    entry.dwSize = sizeof(entry);
    for (DWORD i = 0; i < count && count < 256; ++i) {
      for (BOOL more = Process32FirstW(snapshot, &entry); more && count < 256; more = Process32NextW(snapshot, &entry)) {
        if (entry.th32ParentProcessID != ids[i] || !entry.th32ProcessID) continue;
        DWORD seen = 0;
        while (seen < count && ids[seen] != entry.th32ProcessID) ++seen;
        if (seen != count) continue;
        HANDLE child = OpenProcess(PROCESS_TERMINATE | PROCESS_QUERY_INFORMATION | SYNCHRONIZE,
                                   FALSE, entry.th32ProcessID);
        if (!child) continue;
        /* Reject stale parent identifiers and processes created after the snapshot began. */
        if (!GetProcessTimes(child, &created[count], &ended, &kernel, &user) ||
            CompareFileTime(&created[count], &created[i]) < 0 ||
            CompareFileTime(&created[count], &cutoff) > 0 ||
            WaitForSingleObject(handles[i], 0) != WAIT_TIMEOUT ||
            WaitForSingleObject(child, 0) != WAIT_TIMEOUT) {
          CloseHandle(child);
          continue;
        }
        ids[count] = entry.th32ProcessID;
        handles[count++] = child;
      }
    }
    CloseHandle(snapshot);
  }
  BOOL done = TerminateProcess(handles[0], 1);
  for (DWORD i = 1; i < count; ++i) {
    TerminateProcess(handles[i], 1);
    CloseHandle(handles[i]);
  }
  return done;
}

/* Lua: proc_kill(id) terminates a running child and all processes in its job.
 * @param L lua_State* Lua state holding the process id handle.
 * @return int result 1 value: true when a running process was signalled.
 * @effect Terminates the job tree, falling back to verified descendants when necessary.
 * The reader delivers the exit event asynchronously.
 */
static int l_proc_kill(lua_State *L)
{
  int id = (int)luaL_checkinteger(L, 1);
  int index, done = 0;
  proc_lock_init();
  EnterCriticalSection(&g_proc_lock);
  for (index = 0; index < PROC_SLOTS; index++) {
    proc_slot *slot = &g_slots[index];
    if (slot->used && slot->id == id) {
      if (slot->job && TerminateJobObject(slot->job, 1)) {
        done = 1;
        slot->cancelled = 1;
      } else {
        done = stop_without_job(slot);
        if (done) slot->cancelled = 2;
      }
      break;
    }
  }
  LeaveCriticalSection(&g_proc_lock);
  lua_pushboolean(L, done);
  return 1;
}

/* @struct pending_line One bounded, asynchronous write for the local interactive interpreter.
 * @field pipe HANDLE Private duplicate valid even when the original session exits.
 * @field id int Numeric process identity, never reused for the next selection.
 * @field bytes DWORD Encoded length, including the line terminator.
 * @field data char[] Command line in the selected interpreter's input encoding.
 */
typedef struct pending_line {
  HANDLE pipe;
  int id;
  DWORD bytes;
  char data[];
} pending_line;

/* Complete one terminal write independently of the reader so a full pipe cannot block the GUI.
 * @param parameter LPVOID Owned pending_line.
 * @return DWORD result Always zero after signalling completion.
 * @effect Sends one "sent" event indicating whether the full line was delivered.
 * @ownership Erases the command and closes the private pipe duplicate before returning.
 */
static DWORD WINAPI terminal_write(LPVOID parameter)
{
  pending_line *line = parameter;
  int ok = yaca_write_all(line->pipe, line->data, line->bytes);
  CloseHandle(line->pipe);
  SecureZeroMemory(line->data, line->bytes);
  yaca_event_push("proc", line->id, "sent", ok, NULL, 0);
  free(line);
  return 0;
}

/* Queue one user-entered line for a persistent terminal, never for a model-owned command.
 * @param L lua_State* Process id and bounded, encoded input.
 * @return int result One true on success or nil and the Windows diagnostic.
 * @effect Starts the writer only after duplicating the handle under the process lock.
 * @ownership Transfers the line to the worker. Releases the duplicate on all launch errors.
 * @error Raises for arguments that are not strings or exceed the input limit.
 */
static int l_proc_write(lua_State *L)
{
  int id = (int)luaL_checkinteger(L, 1);
  size_t length;
  const char *text = luaL_checklstring(L, 2, &length);
  luaL_argcheck(L, length && length <= 65536, 2, "invalid input length");
  pending_line *line = malloc(sizeof(*line) + length);
  if (!line) return yaca_push_win_error(L, "terminal", ERROR_OUTOFMEMORY);
  line->pipe = NULL;
  proc_lock_init();
  EnterCriticalSection(&g_proc_lock);
  for (int i = 0; i < PROC_SLOTS; ++i) {
    proc_slot *slot = &g_slots[i];
    if (slot->used && slot->id == id && slot->input && !slot->cancelled) {
      DuplicateHandle(GetCurrentProcess(), slot->input, GetCurrentProcess(), &line->pipe, 0, FALSE, DUPLICATE_SAME_ACCESS);
      break;
    }
  }
  LeaveCriticalSection(&g_proc_lock);
  if (!line->pipe) {
    free(line);
    return yaca_push_win_error(L, "terminal", ERROR_BROKEN_PIPE);
  }
  line->id = id;
  line->bytes = (DWORD)length;
  memcpy(line->data, text, length);
  HANDLE thread = CreateThread(NULL, 0, terminal_write, line, 0, NULL);
  if (!thread) {
    DWORD error = GetLastError();
    CloseHandle(line->pipe);
    SecureZeroMemory(line->data, line->bytes);
    free(line);
    return yaca_push_win_error(L, "terminal writer", error);
  }
  CloseHandle(thread);
  lua_pushboolean(L, 1);
  return 1;
}

static const luaL_Reg proc_functions[] = {
  {"proc_write", l_proc_write},
  {"proc_start", l_proc_start},
  {"proc_kill", l_proc_kill},
  {"proc_network_drives", l_proc_network_drives},
  {NULL, NULL}
};

/* Registers the child process functions into the module table on top of the stack.
 * @param L lua_State* Lua state whose top value is the module table.
 * @return void result Adds functions in place.
 */
void yaca_open_proc(lua_State *L)
{
  luaL_setfuncs(L, proc_functions, 0);
}
