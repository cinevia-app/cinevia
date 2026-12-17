#include <sqlite3.h>

/* Hintergrund-Threads mit niedriger Prioritaet (Server-Sitzung 43, Hintergrund.swift). Nur Linux: `syscall` ist
 * variadisch und aus Swift nicht aufrufbar, darum hier. Gilt nur fuer den aufrufenden Thread (Linux fuehrt nice
 * und ioprio je Thread). Rueckgabe: Bit 1 nice gesetzt, Bit 2 E/A-Prioritaet gesetzt. Keine neue Bibliothek. */
#if defined(__linux__)
#include <unistd.h>
#include <sys/syscall.h>
#include <sys/resource.h>
static inline int filmhort_thread_prioritaet_senken(int nice, int ioklasse, int iostufe) {
    int ok = 0;
    long tid = syscall(SYS_gettid);
    if (setpriority(PRIO_PROCESS, (id_t)tid, nice) == 0) ok |= 1;
#ifdef SYS_ioprio_set
    /* IOPRIO_WHO_PROCESS = 1 (mit einer Thread-Kennung: nur dieser Thread), Klasse in den Bits ab 13 */
    if (syscall(SYS_ioprio_set, 1, (int)tid, (ioklasse << 13) | iostufe) == 0) ok |= 2;
#endif
    return ok;
}
#endif
#if defined(__linux__)
/* Fuer Tests und Log: nice und E/A-Prioritaet des aufrufenden Threads (ioprio wie ioprio_get, -1 bei Fehler). */
static inline int filmhort_thread_nice(void) { return getpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid)); }
static inline int filmhort_thread_ioprio(void) {
#ifdef SYS_ioprio_get
    return (int)syscall(SYS_ioprio_get, 1, (int)syscall(SYS_gettid));
#else
    return -1;
#endif
}
#endif
