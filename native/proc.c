/*
Author: WaterRun
Date: 2026-12-12
File: proc.c
Description: Starts child processes without a console window, streams their merged stdout/stderr to Lua as events and terminates whole process trees through job objects.
*/

#include "yaca.h"

#include <stdlib.h>
#include <string.h>

#define PROC_SLOTS 32
#define PROC_CHUNK 16384

/* @struct proc_slot State of one running child process.
 * @field used int Non-zero while the slot is owned by a running process.
 * @field id int Public handle id reported to Lua.
 * @field process HANDLE Child process handle.
 * @field job HANDLE Job object containing the child tree, or NULL when assignment failed.
 * @field output HANDLE Read end of the merged output pipe.
 * @field cancelled LONG Set to 1 once Lua requested termination.
 */
typedef struct proc_slot {
  int used;
  int id;
  HANDLE process;
  HANDLE job;
  HANDLE output;
  LONG cancelled;
} proc_slot;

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

/* Drain the direct child's output. An inherited writer in another process must not hold Stop open.
 * @param parameter LPVOID Pointer to the proc_slot owned by this thread.
 * @return DWORD result Always 0.
 * @effect Drains the pipe until process exit plus the bytes buffered at exit. Bounds UI events at 4 MiB.
 * @ownership Closes the output, process and optional job handles before releasing the slot.
 */
static DWORD WINAPI proc_reader(LPVOID parameter)
{
  proc_slot *slot = (proc_slot *)parameter;
  char buffer[PROC_CHUNK];
  DWORD got = 0;
  DWORD exit_code = 0;
  int id = slot->id;
  DWORD budget = 4 * 1024 * 1024, tail = 0;
  int exited = 0;
  for (;;) {
    DWORD available = 0;
    if (!exited && WaitForSingleObject(slot->process, 0) == WAIT_OBJECT_0) {
      exited = 1;
      if (!PeekNamedPipe(slot->output, NULL, 0, NULL, &tail, NULL)) break;
    }
    if (exited) {
      if (!tail) break;
      available = tail;
    } else if (!PeekNamedPipe(slot->output, NULL, 0, NULL, &available, NULL)) break;
    if (!available) {
      WaitForSingleObject(slot->process, 20);
      continue;
    }
    if (!ReadFile(slot->output, buffer, min(available, PROC_CHUNK), &got, NULL) || !got) break;
    if (exited) tail -= got;
    if (budget) {
      DWORD accepted = min(got, budget);
      yaca_event_push("proc", id, "data", 0, buffer, accepted);
      budget -= accepted;
    }
  }
  WaitForSingleObject(slot->process, INFINITE);
  GetExitCodeProcess(slot->process, &exit_code);
  EnterCriticalSection(&g_proc_lock);
  yaca_event_push("proc", id, "exit", (long long)(int)exit_code,
                  slot->cancelled ? "cancelled" : NULL, slot->cancelled ? 9 : 0);
  CloseHandle(slot->output);
  CloseHandle(slot->process);
  if (slot->job != NULL) CloseHandle(slot->job);
  memset(slot, 0, sizeof(*slot));
  LeaveCriticalSection(&g_proc_lock);
  return 0;
}

/* Lua: proc_start(command_line, cwd) starts a hidden child with merged output events.
 * @param L lua_State* Lua state holding the full command line and working directory.
 * @return int result 1 on success (yaca process id), 2 on failure (nil, message).
 * @effect Starts a process and a reader thread.
 */
static int l_proc_start(lua_State *L)
{
  WCHAR *directory;
  WCHAR *command = yaca_check_wide_pair(L, 1, 2, &directory);
  SECURITY_ATTRIBUTES inherit;
  STARTUPINFOW startup;
  PROCESS_INFORMATION info;
  HANDLE read_end = NULL, write_end = NULL, null_input;
  HANDLE job;
  HANDLE thread;
  proc_slot *slot = NULL;
  int index;
  DWORD code;
  proc_lock_init();
  inherit.nLength = sizeof(inherit);
  inherit.lpSecurityDescriptor = NULL;
  inherit.bInheritHandle = TRUE;
  if (!CreatePipe(&read_end, &write_end, &inherit, 0)) {
    code = GetLastError();
    free(command);
    free(directory);
    return yaca_push_win_error(L, "pipe", code);
  }
  null_input = INVALID_HANDLE_VALUE;
  if (SetHandleInformation(read_end, HANDLE_FLAG_INHERIT, 0)) {
    null_input = CreateFileW(L"NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &inherit,
                             OPEN_EXISTING, 0, NULL);
  }
  if (null_input == INVALID_HANDLE_VALUE) {
    code = GetLastError();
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
  memset(&info, 0, sizeof(info));
  if (!CreateProcessW(NULL, command, NULL, NULL, TRUE,
                      CREATE_NO_WINDOW | CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT,
                      NULL, directory[0] ? directory : NULL, &startup, &info)) {
    code = GetLastError();
    CloseHandle(read_end);
    CloseHandle(write_end);
    CloseHandle(null_input);
    free(command);
    free(directory);
    return yaca_push_win_error(L, "start process", code);
  }
  free(command);
  free(directory);
  CloseHandle(write_end);
  CloseHandle(null_input);
  job = CreateJobObjectW(NULL, NULL);
  if (job != NULL && !AssignProcessToJobObject(job, info.hProcess)) {
    CloseHandle(job);
    job = NULL; /* already inside a non-nestable job: fall back to TerminateProcess */
  }
  EnterCriticalSection(&g_proc_lock);
  for (index = 0; index < PROC_SLOTS; index++) {
    if (!g_slots[index].used) {
      slot = &g_slots[index];
      slot->used = 1;
      slot->id = g_next_proc_id++;
      slot->process = info.hProcess;
      slot->job = job;
      slot->output = read_end;
      slot->cancelled = 0;
      break;
    }
  }
  LeaveCriticalSection(&g_proc_lock);
  if (slot == NULL) {
    TerminateProcess(info.hProcess, 1);
    CloseHandle(info.hThread);
    CloseHandle(info.hProcess);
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

/* Lua: proc_kill(id) terminates a running child and all processes in its job.
 * @param L lua_State* Lua state holding the process id handle.
 * @return int result 1 value: true when a running process was signalled.
 * @effect Terminates the job tree, or just the direct child when no job was assigned.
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
      done = slot->job != NULL ? TerminateJobObject(slot->job, 1) : TerminateProcess(slot->process, 1);
      if (!done && slot->job) done = TerminateProcess(slot->process, 1);
      if (done) slot->cancelled = 1;
      break;
    }
  }
  LeaveCriticalSection(&g_proc_lock);
  lua_pushboolean(L, done);
  return 1;
}

static const luaL_Reg proc_functions[] = {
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
