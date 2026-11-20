#define _POSIX_C_SOURCE 200809L
#include <sys/statvfs.h>
#ifdef __GLIBC__
#include <malloc.h>
#endif

/* Free and total bytes of the filesystem holding path; 0 on success. */
int xeno_disk_space(const char *path, unsigned long long *free_bytes,
                    unsigned long long *total_bytes) {
    struct statvfs info;
    *free_bytes = 0; *total_bytes = 0;
    if (statvfs(path, &info) != 0) return 1;
    *free_bytes = (unsigned long long)info.f_bavail * info.f_frsize;
    *total_bytes = (unsigned long long)info.f_blocks * info.f_frsize;
    return 0;
}

/* glibc gives each thread that allocates its own arena, up to eight per
   core, and memory freed in one stays with it: with some forty tasks the
   server held hundreds of MB that nothing used.  Two arenas are shared by
   all; an arena still grows as far as it needs.  glibc fixes the limit
   when it makes its first extra arena, so this runs as a constructor,
   before Ada's elaboration starts any task.  0 set, 1 refused, -1 not
   glibc. */
static int arena_limit = -1;

#ifdef __GLIBC__
__attribute__((constructor)) static void xeno_limit_arenas(void) {
    arena_limit = mallopt(M_ARENA_MAX, 2) == 1 ? 0 : 1;
}
#endif

int xeno_arena_limit(void) { return arena_limit; }

/* Gives the kernel back the free pages inside every arena, which glibc
   otherwise keeps for reuse once the busy moment has passed.  No-op
   outside glibc. */
void xeno_heap_trim(void) {
#ifdef __GLIBC__
    (void)malloc_trim(0);
#endif
}

/* Bytes the program holds from malloc, over every arena and the blocks
   mapped on their own: what the arenas keep free is not counted, so it
   is the live heap, which the RSS hides behind the arenas.  0 known, 1
   not glibc 2.33 or later. */
int xeno_heap_in_use(unsigned long long *in_use) {
#if defined(__GLIBC__) && __GLIBC_PREREQ(2, 33)
    struct mallinfo2 info = mallinfo2();
    *in_use = (unsigned long long)info.uordblks + (unsigned long long)info.hblkhd;
    return 0;
#else
    *in_use = 0;
    return 1;
#endif
}
