#include "Proc.h"
#include <errno.h>
#include <mach/mach_time.h>
#include <math.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static double seconds_per_tick;

static ACUsage read_self(void) {
    ACUsage usage;
    if (!ac_usage(getpid(), &usage)) { perror("proc_pid_rusage"); exit(1); }
    return usage;
}

static double waited_seconds(struct rusage ru) {
    return ru.ru_utime.tv_sec + ru.ru_stime.tv_sec +
           (ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6;
}

static int compare(int run) {
    ACUsage before = read_self();
    pid_t worker = fork();
    if (worker == 0) {
        if (run) {
            execl("/usr/bin/make", "make", "-s", "-B", "-j8", "all", NULL);
            _exit(2);
        }
        clock_t start = clock();
        while (clock() - start < CLOCKS_PER_SEC) {
            for (volatile int i = 0; i < 10000; i++) {}
        }
        _exit(0);
    }
    if (worker < 0) { perror("fork"); exit(1); }
    ACUsage zombie = {0};
    if (!run) {
        siginfo_t info;
        if (waitid(P_PID, worker, &info, WEXITED | WNOWAIT) != 0) { perror("waitid"); exit(1); }
        bool readable = ac_usage(worker, &zombie);
        if (!readable || ac_collected(worker, zombie.startTicks)) {
            fprintf(stderr, "Uncollected child lost\n");
            exit(1);
        }
        usleep(120000);
        ACUsage delayed = read_self();
        printf("Delayed reap. Zombie %s, parent credit %llu ticks before wait4\n",
            readable ? "readable" : "unavailable",
            delayed.childUser + delayed.childSystem - before.childUser - before.childSystem);
    }
    struct rusage waited;
    int status;
    if (wait4(worker, &status, 0, &waited) != worker || !WIFEXITED(status) || WEXITSTATUS(status)) {
        fprintf(stderr, "Workload failed\n");
        exit(1);
    }
    if (!run && !ac_collected(worker, zombie.startTicks)) {
        fprintf(stderr, "Collected child still pending (errno %d)\n", errno);
        exit(1);
    }
    ACUsage after = read_self();
    double credited = (after.childUser - before.childUser + after.childSystem - before.childSystem) * seconds_per_tick;
    double reference = waited_seconds(waited);
    double error = fabs(credited / reference - 1);
    double limit = run ? .05 : .02;
    printf("%s %d. libproc %.6fs, wait4 %.6fs, error %.3f%% (%s)\n",
        run ? "make -j8 run" : "CPU burn", run ? run : 1, credited, reference, error * 100,
        reference > 0 && error <= limit ? "PASS" : "FAIL");
    fflush(stdout);
    return reference <= 0 || !(error <= limit);
}

int main(void) {
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    seconds_per_tick = (double)timebase.numer / timebase.denom / 1e9;
    const char *temp = getenv("TMPDIR");
    if (!temp || temp[0] != '/') temp = "/tmp";
    char workspace[PATH_MAX];
    int length = snprintf(workspace, sizeof(workspace), "%s/agentcorner-bench.XXXXXX", temp);
    if (length < 0 || (size_t)length >= sizeof(workspace) || !mkdtemp(workspace) || chdir(workspace)) {
        fprintf(stderr, "Could not create benchmark directory\n");
        return 1;
    }
    FILE *makefile = fopen("Makefile", "wx");
    if (!makefile) return 1;
    fprintf(makefile, "all:");
    for (int i = 0; i < 192; ++i) {
        char name[40];
        snprintf(name, sizeof(name), "worker%d.c", i);
        FILE *source = fopen(name, "wx");
        if (!source) return 1;
        fprintf(source, "int worker%d(int x) { return x * %d; }\n", i, i + 1);
        fclose(source);
        fprintf(makefile, " worker%d.o", i);
    }
    fprintf(makefile, "\n%%.o: %%.c\n\t/usr/bin/clang -c $< -o $@\n");
    fclose(makefile);
    int failures = 0;
    for (int run = 0; run <= 3; ++run) failures += compare(run);
    unlink("Makefile");
    for (int i = 0; i < 192; ++i) {
        char name[40];
        snprintf(name, sizeof(name), "worker%d.c", i);
        unlink(name);
        snprintf(name, sizeof(name), "worker%d.o", i);
        unlink(name);
    }
    if (chdir("/") || rmdir(workspace)) { perror("benchmark cleanup"); return 1; }
    return failures != 0;
}
