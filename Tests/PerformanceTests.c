// Offline fixtures only. The live sampler and process probes are excluded.
#define PERFORMANCE_TESTS
#include "performance.c"
#include <assert.h>

int main(void) {
    assert(on_schedule(5.01, 5.01, 5));
    assert(on_schedule(7.02, 7.02, 7));   // Short final interval.
    assert(!on_schedule(5.01, 5.51, 5)); // Sleep.
    assert(!on_schedule(8.01, 8.01, 7)); // Suspended sampler.

    Process first = {.pid = 1, .usage = {.ri_proc_start_abstime = 10, .ri_user_time = 3,
                     .ri_system_time = 5, .ri_interrupt_wkups = 2, .ri_diskio_byteswritten = 8}};
    Process next = first;
    next.usage.ri_user_time += 6;
    next.usage.ri_system_time += 2;
    next.usage.ri_interrupt_wkups++;
    next.usage.ri_diskio_byteswritten += 4;
    uint64_t menu = 0, engine = 0, wakes = 0, writes = 0;
    assert(add_counters(&first, &next, &menu, &wakes, &writes));
    next.usage.ri_user_time++;
    assert(add_counters(&first, &next, &engine, &wakes, &writes));
    assert(menu == 8 && engine == 9 && wakes == 2 && writes == 8);

    Process bad = next;
    uint64_t *counters[] = {&bad.usage.ri_user_time, &bad.usage.ri_system_time,
                            &bad.usage.ri_interrupt_wkups, &bad.usage.ri_diskio_byteswritten};
    for (size_t i = 0; i < sizeof(counters) / sizeof(*counters); ++i) {
        bad = next;
        *counters[i] -= 1;
        assert(!add_counters(&next, &bad, &menu, &wakes, &writes));
    }
    bad = next;
    bad.pid++;
    assert(!add_counters(&next, &bad, &menu, &wakes, &writes));
    bad = next;
    bad.usage.ri_proc_start_abstime++;
    assert(!add_counters(&next, &bad, &menu, &wakes, &writes));
    assert(menu == 8 && engine == 9 && wakes == 2 && writes == 8);
    puts("Performance timing, counter resets and per-role CPU fixtures passed");
    return 0;
}
