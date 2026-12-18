#include <sqlite3.h>

/* Background threads with low priority (server session 43, Background.swift). Linux only: `syscall` is
 * variadic and cannot be called from Swift, hence here. Applies only to the calling thread (Linux keeps nice
 * and ioprio per thread). Return value: bit 1 nice set, bit 2 I/O priority set. No new library. */
#if defined(__linux__)
#include <unistd.h>
#include <sys/syscall.h>
#include <sys/resource.h>
static inline int cinevia_thread_priority_lower(int nice, int io_class, int io_level) {
    int ok = 0;
    long tid = syscall(SYS_gettid);
    if (setpriority(PRIO_PROCESS, (id_t)tid, nice) == 0) ok |= 1;
#ifdef SYS_ioprio_set
    /* IOPRIO_WHO_PROCESS = 1 (with a thread id: only this thread), class in the bits from 13 */
    if (syscall(SYS_ioprio_set, 1, (int)tid, (io_class << 13) | io_level) == 0) ok |= 2;
#endif
    return ok;
}
#endif
#if defined(__linux__)
/* For tests and log: nice and I/O priority of the calling thread (ioprio like ioprio_get, -1 on error). */
static inline int cinevia_thread_nice(void) { return getpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid)); }
static inline int cinevia_thread_ioprio(void) {
#ifdef SYS_ioprio_get
    return (int)syscall(SYS_ioprio_get, 1, (int)syscall(SYS_gettid));
#else
    return -1;
#endif
}
#endif
