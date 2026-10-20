/* Test-only preload: reproduce Linux filesystems without RENAME_NOREPLACE. */
#include <errno.h>
#include <stdlib.h>

int renameat2(int oldfd, const char *oldpath, int newfd,
              const char *newpath, unsigned int flags) {
    (void)oldfd; (void)oldpath; (void)newfd; (void)newpath; (void)flags;
    const char *value = getenv("XENO_TEST_RENAME_ERRNO");
    errno = value ? atoi(value) : EINVAL;
    return -1;
}
