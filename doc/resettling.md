# Resettling

Resettling is a private advanced-user operation for rebuilding social graph
edges after federation drift.

When an authenticated user triggers resettling, Stabbypossum:

- sends an idempotent `Follow` activity to every actor in the user's
  `following` list;
- sends an idempotent `Follow` activity to every actor in the user's
  `followers` list;
- keeps existing follower records unchanged when a remote actor cannot be
  reached or rejects the request.

The operation does not send `Accept` activities and does not delete followers.
Remote actors that still consider the local user valid can accept or ignore the
new follow request according to their own policy; actors that no longer accept
the relation can reject it.
