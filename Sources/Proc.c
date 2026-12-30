#include "Proc.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <sys/proc.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <string.h>
#include <unistd.h>
#include <uuid/uuid.h>

int ac_list(uid_t uid, pid_t *output, int capacity) {
    int bytes = proc_listpids(PROC_UID_ONLY, uid, output, capacity * sizeof(pid_t));
    return bytes > 0 ? bytes / (int)sizeof(pid_t) : -1;
}

int ac_children(pid_t parent, pid_t *output, int capacity) {
    if (parent <= 0 || capacity <= 0) return -1;
    int bytes = proc_listpids(PROC_PPID_ONLY, (uint32_t)parent, output, capacity * sizeof(pid_t));
    return bytes < 0 ? -1 : bytes / (int)sizeof(pid_t);
}

bool ac_process(pid_t pid, ACProcess *output) {
    struct proc_bsdinfo info = {0};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)
        || info.pbi_pid != (uint32_t)pid) return false;
    *output = (ACProcess){
        .pid = pid, .parent = info.pbi_ppid, .group = info.pbi_pgid, .uid = info.pbi_uid,
        .start = info.pbi_start_tvsec * 1000000ULL + info.pbi_start_tvusec,
        .terminal = (info.pbi_flags & PROC_FLAG_CONTROLT) && info.e_tdev != UINT32_MAX,
        .zombie = info.pbi_status == SZOMB
    };
    if (info.pbi_name[0]) memcpy(output->name, info.pbi_name, sizeof(info.pbi_name));
    else memcpy(output->name, info.pbi_comm, sizeof(info.pbi_comm));
    return true;
}

bool ac_usage(pid_t pid, ACUsage *output) {
    struct rusage_info_v2 ru = {0};
    uint64_t before = mach_absolute_time();
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&ru) != 0) return false;
    *output = (ACUsage){
        .user = ru.ri_user_time, .system = ru.ri_system_time,
        .childUser = ru.ri_child_user_time, .childSystem = ru.ri_child_system_time,
        .footprint = ru.ri_phys_footprint, .startTicks = ru.ri_proc_start_abstime,
        .childElapsed = ru.ri_child_elapsed_abstime, .exitTicks = ru.ri_proc_exit_abstime,
        .readTicks = before
    };
    return true;
}

// A child that exited may already be absent from proc_pidinfo even
// though its parent has yet to collect it. This only proves it isn't live.
bool ac_gone(pid_t pid) {
    struct proc_bsdinfo info = {0};
    errno = 0;
    int result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info));
    return (result <= 0 && errno == ESRCH)
        || (result == sizeof(info) && info.pbi_pid == (uint32_t)pid && info.pbi_status == SZOMB);
}

// Require the rusage record to disappear before retiring a transfer.
// Permission and transient errors are not proof of collection.
bool ac_collected(pid_t pid, uint64_t startTicks) {
    ACUsage usage;
    errno = 0;
    if (ac_usage(pid, &usage)) return usage.startTicks != startTicks;
    return errno == ESRCH;
}

// A verified row can identify a shell even if its first counter read
// failed. No start tick is available to compare in this case.
bool ac_waited(pid_t pid) {
    ACUsage usage;
    errno = 0;
    return !ac_usage(pid, &usage) && errno == ESRCH;
}

bool ac_executable(pid_t pid, char *output, int capacity) {
    return proc_pidpath(pid, output, capacity) > 0;
}

bool ac_directory(pid_t pid, char *output, int capacity) {
    struct proc_vnodepathinfo paths = {0};
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, sizeof(paths)) != sizeof(paths))
        return false;
    const char *cwd = paths.pvi_cdir.vip_path;
    return cwd[0] == '/' && strlcpy(output, cwd, capacity) < (size_t)capacity;
}

// Only compare device/inode numbers. Never fetch paths of the server's
// other open files, open a lock file, or read any thread data.
int ac_open_thread_locks(pid_t pid, const char *directory) {
    int fd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat dir;
    if (fstat(fd, &dir) < 0 || dir.st_uid != getuid()) { close(fd); return -1; }
    DIR *entries = fdopendir(fd);
    if (!entries) { close(fd); return -1; }

    int result = -1;
    struct proc_fdinfo *files = NULL;
    uint64_t *inodes = NULL;
    int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (size <= 0 || size > 65536 * (int)sizeof(*files)) goto done;
    size += 32 * (int)sizeof(*files);
    files = malloc(size);
    if (!files) goto done;
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, files, size);
    if (bytes <= 0 || bytes >= size) goto done;
    int count = bytes / (int)sizeof(*files);
    inodes = calloc(count, sizeof(*inodes));
    if (!inodes) goto done;
    int used = 0;
    bool incomplete = false;
    for (int i = 0; i < count; i++) {
        if (files[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfo info;
        if (proc_pidfdinfo(pid, files[i].proc_fd, PROC_PIDFDVNODEINFO, &info, sizeof(info)) != sizeof(info)) {
            incomplete = true;
            continue;
        }
        const struct vinfo_stat *file = &info.pvi.vi_stat;
        if (file->vst_dev == (uint32_t)dir.st_dev && file->vst_uid == dir.st_uid &&
            S_ISREG(file->vst_mode) && file->vst_size == 0 && file->vst_nlink == 1) {
            inodes[used++] = file->vst_ino;
        }
    }
    result = 0;
    while (used) {
        errno = 0;
        struct dirent *entry = readdir(entries);
        if (!entry) {
            if (errno) incomplete = true;
            break;
        }
        if (entry->d_type != DT_REG || entry->d_namlen != 41 || strcmp(entry->d_name + 36, ".lock")) continue;
        for (int i = 0; i < used; i++) {
            if (entry->d_ino != inodes[i]) continue;
            char name[37];
            uuid_t uuid;
            memcpy(name, entry->d_name, 36);
            name[36] = '\0';
            if (uuid_parse(name, uuid) == 0) result++;
            break; // Multiple descriptors for the same lock count once.
        }
    }
    // A failed descriptor or directory read cannot prove the last marker closed.
    if (result == 0 && incomplete) result = -1;
done:
    free(inodes);
    free(files);
    closedir(entries);
    return result;
}

// Aggregate counters only. The caller samples at the normal panel cadence.
ACMachine ac_machine(void) {
    ACMachine result = {0};
    host_t host = mach_host_self();
    if (!MACH_PORT_VALID(host)) return result;
    vm_statistics64_data_t vm = {0};
    mach_msg_type_number_t n = HOST_VM_INFO64_COUNT;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &n) == KERN_SUCCESS &&
        n >= HOST_VM_INFO64_COUNT) {
        result.hasMemory = true;
        result.anonymous = vm.internal_page_count;
        result.purgeable = vm.purgeable_count;
        result.wired = vm.wire_count;
        result.compressed = vm.compressor_page_count;
        result.pageSize = vm_kernel_page_size;
    }
    host_cpu_load_info_data_t cpu = {0};
    n = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&cpu, &n) == KERN_SUCCESS &&
        n >= HOST_CPU_LOAD_INFO_COUNT) {
        result.hasCPU = true;
        result.user = cpu.cpu_ticks[CPU_STATE_USER];
        result.system = cpu.cpu_ticks[CPU_STATE_SYSTEM];
        result.nice = cpu.cpu_ticks[CPU_STATE_NICE];
        result.idle = cpu.cpu_ticks[CPU_STATE_IDLE];
    }
    mach_port_deallocate(mach_task_self(), host);
    return result;
}
