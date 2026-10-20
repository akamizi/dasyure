# Memory audit: spool-v2 working tree

Static ownership/lifetime review, 2026-09-07. This is not a heap profile or
a claim that the production RSS trend has been fully explained. Production
was identified as f268f6c; the new local-delivery code is not deployed there.

## Release findings

1. **OpenSSL verification early returns leak allocations.**
   `Stabbypossum_S2S_HTTP.Verify_RSA_SHA256` returns after a failed PEM read
   without freeing its BIO; context creation/init/update failures bypass
   cleanup of the BIO/key/context already allocated. The ordinary final
   signature rejection path does free these objects. This is distinct from
   the exception handler, which is not run on an ordinary return.
   Fixed in the working tree by a limited-controlled native resource guard
   in `Stabbypossum_RSA_Verification`. Focused regressions passed for valid and
   invalid signatures, repeated malformed PEM, and a real Ed25519 key which
   fails RSA/SHA256 initialization. Acquisition/release counts are checked.

2. **Local delivery retained historical identities in process memory.**
   The removed `Journal_Index.Remember` maintained entry/key/object bindings,
   including tombstones. Updates reused identity entries, but new identities
   grew the map without eviction. Recovery capped journal mutation records
   at 100,000, whereas runtime publication had no corresponding cap.
   The disk bound counts mutations, not unique identities, so repeated edits
   alone can exceed it. This is reachable retained data, not lost pointers.
   A durable, bounded lookup/checkpoint design must preserve identity binding
   and anti-resurrection semantics; deleting tombstones blindly is unsafe.
   Replacement: latest state and identity bindings are point
   records on disk, without an application cache or historical RAM index.
   Linux's page cache supplies filesystem caching. Only bounded per-operation
   data and synchronization remain in memory; migration streams the journal.
   Pending mutation recovery must preserve counts and tombstones across crashes.
   Direct-store regression passed with 3,000 point records, duplicate/stale
   writes, ambiguous object bindings, a corrupt key binding, a simulated
   hashed-path identity collision, pending-file lifecycle, and a tombstone
   protected against an older upsert. A separate process then read the oldest,
   middle, and latest records and the tombstone without loading an index.
   Both full three-peer worker integration gates passed on 2026-09-12.
   The final direct-store rerun also rejects a malformed projection at write
   time instead of publishing a record that would fail subsequent reads.
   The existing FS directory scanner uses `Ada.Directories.Start_Search`:
   the installed GNAT 12 implementation materializes directory names in a
   temporary vector. Journal streaming therefore does not imply a completely
   constant-memory directory rebuild. That temporary search state is finalized;
   it is distinct from retaining every historical identity for process lifetime.

3. **Admission retains zero-count source buckets.**
   `Ledger.Remove_Charge` removes the charge but replaces authority totals
   with zero rather than deleting their map entry. The authority map therefore
   grows with historical distinct sources even after their jobs are drained.
   Fixed in the working tree: remove authority/base totals only when both
   files and bytes reach zero, under the ledger lock. The admission selftest
   now churns 3,000 distinct authorities across two partitions and observes
   actual map cardinality returning to baseline after every final release.
   It also checks that releasing the first partition retains the second
   partition's counts and duplicate cancellation does not recreate buckets.
   Build and admission runtime selftest passed after this change.

## Checked distinctions

- Scheduler controls are removed when claimed; logical identities are
  forgotten on successful acknowledgement. Pending/quarantined backlog and
  temporary container copies are not evidence of a completed-job leak.
- Publisher/worker/sanitizer session caches are keyed by local partition;
  they do not append one permanent handle per activity.
- Rate-limit cookie storage and wallet cache have fixed slot counts.
- Local vectors/strings normally finalize at scope exit; matching every
  Append with an explicit Delete is neither required nor sufficient.
- The old email argument leak has been removed from the queue implementation
  into the email helper. Arguments start null and are individually allocated
  inside the cleanup-protected scope, including partial allocation failures.
  Four focused regressions passed: configured enqueue, explicit disable,
  absent SMTP configuration, and acknowledgement of an old email job after
  SMTP removal. CLI editor argument allocation is a
  separate short-lived-process case, not server traffic growth.

No production restart or memory-tuning change was made during this audit.
