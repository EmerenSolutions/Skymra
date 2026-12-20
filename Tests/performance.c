// Read-only, opt-in measurement. No app launches, location reads or display calls.
// Build and run as described in Docs/Performance.md.
#include <libproc.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/resource.h>

typedef struct {
    pid_t pid, parent;
    struct rusage_info_v4 usage;
} Process;

// Only continuous time advances during sleep. Check each sample against its
// absolute deadline too, so pausing the sampler cannot hide a missed interval.
static int on_schedule(double awake, double continuous, long deadline) {
    return fabs(continuous - awake) < 0.1 && fabs(awake - deadline) < 1.0;
}

// Compare adjacent samples before unsigned subtraction. A transient reset
// can be hidden by totals that recover before the last sample.
static int add_counters(const Process *previous, const Process *current,
                        uint64_t *cpu, uint64_t *wakes, uint64_t *writes) {
    const struct rusage_info_v4 *a = &previous->usage, *b = &current->usage;
    if (previous->pid != current->pid || a->ri_proc_start_abstime != b->ri_proc_start_abstime ||
        b->ri_user_time < a->ri_user_time || b->ri_system_time < a->ri_system_time ||
        b->ri_interrupt_wkups < a->ri_interrupt_wkups || b->ri_diskio_byteswritten < a->ri_diskio_byteswritten)
        return 0;
    *cpu += (b->ri_user_time - a->ri_user_time) + (b->ri_system_time - a->ri_system_time);
    *wakes += b->ri_interrupt_wkups - a->ri_interrupt_wkups;
    *writes += b->ri_diskio_byteswritten - a->ri_diskio_byteswritten;
    return 1;
}

#ifndef PERFORMANCE_TESTS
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
    if (mach_timebase_info(&tb) != KERN_SUCCESS || !tb.numer || !tb.denom) return 1;
    double scale = (double)tb.numer / tb.denom / 1e9;
    Process previous[2], now[2];
    uint64_t cpu[2] = {0}, wakes = 0, writes = 0, peak = 0;
    uint64_t start = mach_absolute_time(), continuous_start = mach_continuous_time();
    double elapsed;
    long deadline = 0;
    int samples = 0;
    for (;;) {
        if (!sample(executable, now)) {
            fprintf(stderr, "Expected exactly one running Skymra app and its engine. Discard this run.\n");
            return 1;
        }
        uint64_t tick = mach_absolute_time(), continuous = mach_continuous_time();
        elapsed = (tick - start) * scale;
        if (!on_schedule(elapsed, (continuous - continuous_start) * scale, deadline)) {
            fprintf(stderr, "Sleep or a sampling gap interrupted the measurement. Discard this run.\n");
            return 1;
        }
        if (!samples) { // Align the interval with the baseline counters.
            start = tick;
            continuous_start = continuous;
        }
        for (int i = 0; i < 2; ++i) {
            if (samples && !add_counters(&previous[i], &now[i], &cpu[i], &wakes, &writes)) {
                fprintf(stderr, "A process restarted or a counter decreased. Discard this run.\n");
                return 1;
            }
        }
        memcpy(previous, now, sizeof(previous));
        ++samples;
        uint64_t footprint = now[0].usage.ri_phys_footprint + now[1].usage.ri_phys_footprint;
        if (footprint > peak) peak = footprint;
        if (deadline == seconds) break;
        deadline = deadline + 5 < seconds ? deadline + 5 : seconds;
        if (mach_wait_until(start + (uint64_t)(deadline / scale)) != KERN_SUCCESS) {
            fprintf(stderr, "Sampling wait interrupted. Discard this run.\n");
            return 1;
        }
    }
    double menu = cpu[0] * scale, engine = cpu[1] * scale;
    printf("samples=%d seconds=%.2f cpu_seconds=%.6f cpu_pct_one_core=%.4f peak_MiB=%.2f "
           "interrupt_wakes=%llu disk_bytes_written=%llu menu_cpu_seconds=%.6f engine_cpu_seconds=%.6f "
           "menu_cpu_pct_one_core=%.4f engine_cpu_pct_one_core=%.4f\n",
           samples, elapsed, menu + engine, (menu + engine) * 100 / elapsed, peak / 1048576.0,
           (unsigned long long)wakes, (unsigned long long)writes, menu, engine,
           menu * 100 / elapsed, engine * 100 / elapsed);
    return 0;
}
#endif
