# NFS publication portability hotfix

Production reported `AMBIGUOUS_IO` at `publish-v2` when migrating terminal
global/user jobs. Partition recovery succeeded. The old error record did not
identify the underlying syscall or errno; the production cause is not yet
confirmed by a syscall trace.

The FS no-replace adapter previously required Linux renameat2 support. It now
falls back on EINVAL, ENOSYS or EOPNOTSUPP to an absence check followed by POSIX
rename, under the existing canonical mutation gate. Existing targets (including
symlinks) are rejected. All existing file/directory durability checks remain.

This fallback depends on the supported deployment contract: one process owns
the basedir, all mutations use the FS helper, and no external writer changes
the directory. It is not an atomic no-replace operation against other processes.
No NAS brand or kernel version check is used. Other errors are not suppressed.

Error logging now identifies publication step, source/destination and queue ID;
native rename/sync failures record operation, path and errno; publication
exceptions record their name, never message bodies or credentials.

Focused regression:

```sh
alr -n exec -- gprbuild -P fs_nfs_rename_tests.gpr -p -j4
gcc -Wall -Wextra -Werror -shared -fPIC tests/nfs_rename_unsupported.c \
  -o /tmp/xeno-nfs-unsupported.so
for code in 22 38 95; do
  nfs_test_dir=$(mktemp -d /dev/shm/xeno-nfs-rename.XXXXXX)
  XENO_TEST_RENAME_ERRNO="$code" LD_PRELOAD=/tmp/xeno-nfs-unsupported.so \
    obj/fs-nfs-rename/stabbypossum_fs_nfs_rename_selftest "$nfs_test_dir"
done
```

All three injected unsupported-operation cases passed, including retaining
the exact original bytes when the destination exists. This is fault injection,
not a production NFS integration test. The user explicitly waived the full
smoke/federation rerun for this emergency fix and requested build then push.
