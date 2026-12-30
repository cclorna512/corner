#include "Proc.h"
#include <mach/mach_time.h>
#include <stdio.h>
#include <unistd.h>

int main(void) {
    ACProcess process;
    ACUsage usage;
    char executable[4096];
    pid_t pid = getpid(), pids[4096];
    int count = ac_list(getuid(), pids, 4096);
    bool found = false;
    for (int i = 0; i < count; ++i) found |= pids[i] == pid;
    if (!found || !ac_process(pid, &process) || process.uid != getuid() || !process.start
        || !ac_executable(pid, executable, sizeof(executable)) || executable[0] != '/'
        || !ac_usage(pid, &usage) || !usage.footprint
        || !usage.startTicks || usage.startTicks > mach_absolute_time()) {
        perror("libproc probe failed");
        return 1;
    }
    printf("libproc OK. PID %d, uid %d, terminal %d, %llu bytes, %s\n",
        pid, process.uid, process.terminal, usage.footprint, executable);
}
