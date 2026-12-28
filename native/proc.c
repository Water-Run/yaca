/*
Author: WaterRun
Date: 2026-12-29
File: proc.c
Description: Starts child processes without a console window, streams their merged stdout/stderr to Lua as events and terminates whole process trees through job objects.
*/

#include "yaca.h"
#include <tlhelp32.h>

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

/* Choose what happens to the processes of a job when its last handle closes.
 * @param job HANDLE Job object or NULL.
 * @param end int Nonzero to end them, which also covers a forced end of yaca. Zero to let them run on, as a window opened
 *        by a finished command must.
 * @return void result No return value.
 * @effect Replaces the limits of the job. Windows 2000 does not know this limit and keeps the processes.
 */
static void job_ends_children(HANDLE job, int end)
{
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits;
  if (!job) return;
  memset(&limits, 0, sizeof(limits));
  limits.BasicLimitInformation.LimitFlags = end ? JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE : 0;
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
 * @ownership The caller closes both process handles and the job.
 */
static BOOL start_in_job(WCHAR *command, const WCHAR *directory, STARTUPINFOW *startup, PROCESS_INFORMATION *info, HANDLE *job)
{
  static LONG leave; /* 0 join directly, 1 leave the outer job first, 2 no job possible */
  const DWORD flags = CREATE_NO_WINDOW | CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT;
  *job = NULL;
  for (LONG mode = leave;; mode++) {
    if (!CreateProcessW(NULL, command, NULL, NULL, TRUE, flags | (mode == 1 ? CREATE_BREAKAWAY_FROM_JOB : 0),
                        NULL, directory, startup, info)) {
      if (mode != 1 || GetLastError() != ERROR_ACCESS_DENIED) return FALSE;
      continue;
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

/* Lua: proc_start(command_line, cwd, source?, interactive?) starts a hidden child with merged output.
 * Events are "data", an optional "omitted" with a byte count before the retained end, and "exit".
 * @param L lua_State* Command, working directory, optional script or a persistent local terminal flag.
 * @return int result 1 on success (yaca process id), 2 on failure (nil, message).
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
  proc_lock_init();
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
  return 1;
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
