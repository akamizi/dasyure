#define _POSIX_C_SOURCE 200809L
#include <sys/statvfs.h>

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
