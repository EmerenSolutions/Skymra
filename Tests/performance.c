// Read-only, opt-in measurement. No app launches, location reads or display calls.
// Build and run as described in Docs/Performance.md.
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    pid_t pid, parent;
    struct rusage_info_v4 usage;
} Process;

// Accept exactly one menu process and its direct child at this executable path.
// A restart, diagnostic invocation or missing process invalidates the run.
static int sample(const char *executable, Process pair[2]) {
    pid_t ids[16384];
    int count = proc_listallpids(ids, sizeof(ids));
    if (count <= 0 || count >= (int)(sizeof(ids) / sizeof(*ids))) return 0;
    int seen = 0;
    for (int i = 0; i < count; ++i) {
        char name[256], path[PROC_PIDPATHINFO_MAXSIZE];
        pid_t pid = ids[i];
        if (pid <= 0 || proc_name(pid, name, sizeof(name)) <= 0 || strcmp(name, "Skymra")) continue;
        if (proc_pidpath(pid, path, sizeof(path)) <= 0 || strcmp(path, executable)) continue;
        struct proc_bsdinfo info = {0};
        if (seen == 2 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)) return 0;
        Process *p = &pair[seen++];
        p->pid = pid;
        p->parent = info.pbi_ppid;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&p->usage)) return 0;
    }
    if (seen != 2) return 0;
    if (pair[0].parent == pair[1].pid) {
        Process swap = pair[0];
        pair[0] = pair[1];
        pair[1] = swap;
    }
    return pair[1].parent == pair[0].pid;
}

int main(int argc, char **argv) {
    char executable[PROC_PIDPATHINFO_MAXSIZE], *suffix = NULL;
    long seconds = argc == 3 ? strtol(argv[2], &suffix, 10) : 0;
    if (seconds < 1 || seconds > 86400 || *suffix || !realpath(argv[1], executable)) {
        fprintf(stderr, "Usage: measure /path/to/Skymra.app/Contents/MacOS/Skymra seconds (1-86400)\n");
        return 2;
    }
    mach_timebase_info_data_t tb;
    if (mach_timebase_info(&tb) != KERN_SUCCESS) return 1;
    double scale = (double)tb.numer / tb.denom / 1e9;
    Process first[2], now[2];
    uint64_t peak = 0, start = mach_absolute_time();
    double elapsed;
    int samples = 0;
    do {
        if (!sample(executable, now)) {
            fprintf(stderr, "Expected exactly one running Skymra app and its engine. Discard this run.\n");
            return 1;
        }
        if (!samples) memcpy(first, now, sizeof(first));
        for (int i = 0; i < 2; ++i) {
            if (first[i].pid != now[i].pid ||
                first[i].usage.ri_proc_start_abstime != now[i].usage.ri_proc_start_abstime) {
                fprintf(stderr, "A process restarted. Discard this run.\n");
                return 1;
            }
        }
        ++samples;
        uint64_t footprint = now[0].usage.ri_phys_footprint + now[1].usage.ri_phys_footprint;
        if (footprint > peak) peak = footprint;
        elapsed = (mach_absolute_time() - start) * scale;
        if (elapsed >= seconds) break;
        unsigned delay = (unsigned)(seconds - (long)elapsed);
        sleep(delay < 5 ? delay : 5);
    } while (1);
    uint64_t cpu = 0, wakes = 0, writes = 0;
    for (int i = 0; i < 2; ++i) {
        struct rusage_info_v4 a = first[i].usage, b = now[i].usage;
        cpu += (b.ri_user_time - a.ri_user_time) + (b.ri_system_time - a.ri_system_time);
        wakes += b.ri_interrupt_wkups - a.ri_interrupt_wkups;
        writes += b.ri_diskio_byteswritten - a.ri_diskio_byteswritten;
    }
    printf("samples=%d seconds=%.2f cpu_seconds=%.6f cpu_pct_one_core=%.4f peak_MiB=%.2f interrupt_wakes=%llu disk_bytes_written=%llu\n",
           samples, elapsed, cpu * scale, cpu * scale * 100 / elapsed, peak / 1048576.0,
           (unsigned long long)wakes, (unsigned long long)writes);
    return 0;
}
