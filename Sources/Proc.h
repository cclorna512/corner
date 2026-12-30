#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

typedef struct {
    pid_t pid, parent, group;
    uid_t uid;
    uint64_t start;
    bool terminal, zombie;
    char name[65];
} ACProcess;

typedef struct {
    uint64_t user, system, childUser, childSystem, footprint, startTicks;
    uint64_t childElapsed, exitTicks, readTicks;
} ACUsage;

// Returns the number of PIDs, or a negative number on failure.
int ac_list(uid_t uid, pid_t *output, int capacity);
int ac_children(pid_t parent, pid_t *output, int capacity);
bool ac_process(pid_t pid, ACProcess *output);
bool ac_usage(pid_t pid, ACUsage *output);
bool ac_gone(pid_t pid);
bool ac_collected(pid_t pid, uint64_t startTicks);
bool ac_waited(pid_t pid);
bool ac_executable(pid_t pid, char *output, int capacity);
bool ac_directory(pid_t pid, char *output, int capacity);
// Count distinct thread lock files open in a verified local desktop server.
// Returns -1 when the directory or descriptor metadata is unavailable.
int ac_open_thread_locks(pid_t pid, const char *directory);

typedef struct {
    bool hasMemory, hasCPU;
    uint64_t anonymous, purgeable, wired, compressed, pageSize;
    uint32_t user, system, nice, idle;
} ACMachine;
ACMachine ac_machine(void);
