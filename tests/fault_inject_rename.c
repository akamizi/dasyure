/*
 * LD_PRELOAD fault-injection shim used only by
 * tests/run_rename_fault_selftest.sh.
 *
 * Regression coverage for the Overwrite=False durable-write rename leak in
 * src/helpers/stabbypossum_fs.adb (Write_Durable_Exact_Text_File_Under and
 * Write_Durable_Exact_Storage_File_Under): when the final same-directory
 * rename() of the ".tmp" staging file onto its destination fails, the
 * orphaned ".tmp" file must not survive the call.
 *
 * There is no in-process way to make a same-directory rename() fail
 * deterministically (without a race) while still leaving the source file
 * present and deletable: same-directory rename() and unlink() require
 * identical directory permissions on stock POSIX filesystems, so a
 * permission-based fault blocks the best-effort cleanup delete just as much
 * as it blocks the rename itself. Interposing libc's rename() via
 * LD_PRELOAD lets the test fail exactly one, specifically-named rename()
 * call (matched by its exact destination path) while leaving every other
 * filesystem operation - including the cleanup unlink() the fix performs -
 * completely unaffected.
 *
 * STABBYPOSSUM_FAULT_RENAME_TARGET may name more than one destination path,
 * separated by ':', so a single run can fault-inject both the spool-domain
 * and storage-domain durable-write call sites.
 *
 * Build:
 *   gcc -shared -fPIC -o librename_fault.so fault_inject_rename.c -ldl
 *
 * Use:
 *   LD_PRELOAD=./librename_fault.so \
 *   STABBYPOSSUM_FAULT_RENAME_TARGET=/abs/path/one:/abs/path/two \
 *   ./bin/stabbypossum spool-selftest <basedir>
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>

typedef int (*rename_fn) (const char *, const char *);
typedef int (*renameat2_fn) (int, const char *, int, const char *, unsigned int);

static int
is_fault_target (const char *newpath)
{
  const char *list;
  const char *cursor;
  const char *sep;
  size_t seg_len;

  if (newpath == (const char *) 0)
    {
      return 0;
    }

  list = getenv ("STABBYPOSSUM_FAULT_RENAME_TARGET");
  if (list == (const char *) 0)
    {
      return 0;
    }

  cursor = list;
  while (*cursor != '\0')
    {
      sep = strchr (cursor, ':');
      seg_len = (sep != (const char *) 0)
        ? (size_t) (sep - cursor) : strlen (cursor);

      if (seg_len > 0
          && strlen (newpath) == seg_len
          && strncmp (newpath, cursor, seg_len) == 0)
        {
          return 1;
        }

      if (sep == (const char *) 0)
        {
          break;
        }
      cursor = sep + 1;
    }

  return 0;
}

int
rename (const char *oldpath, const char *newpath)
{
  static rename_fn real_rename = (rename_fn) 0;

  if (!real_rename)
    {
      real_rename = (rename_fn) dlsym (RTLD_NEXT, "rename");
    }

  if (is_fault_target (newpath))
    {
      errno = EACCES;
      return -1;
    }

  return real_rename (oldpath, newpath);
}

/* The spool-v2 FS helper uses atomic no-replace publication. */
int
renameat2 (int olddirfd, const char *oldpath, int newdirfd,
           const char *newpath, unsigned int flags)
{
  renameat2_fn real_call = (renameat2_fn) dlsym (RTLD_NEXT, "renameat2");
  if (is_fault_target (newpath))
    {
      errno = EACCES;
      return -1;
    }
  if (!real_call)
    {
      errno = ENOSYS;
      return -1;
    }
  return real_call (olddirfd, oldpath, newdirfd, newpath, flags);
}
