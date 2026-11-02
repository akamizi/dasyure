# Moving an account (FEP-7628)

An account can move to another one, here or on another server, and
take its followers along. Both sides are on the Identity panel, in the
Resettling card, under Moving.

Resettling and moving are different things. Resettling keeps the same
account on a rebuilt server, with its old key. Moving changes account.

## Coming here

The new account names the old one under **Also known as**. It is
published as `alsoKnownAs`, with an Update. The move is then started on
the old server.

## Leaving

Under **Move to another account**, the new address is entered and the
move confirmed. The new account has to name this one as also known as;
otherwise the move is refused.

Then, in this order:

1. The account is marked moved. Its actor carries `movedTo`, and an
   Update says so.
2. Every follower gets a `Move` from this account to the new one.
   Their servers follow the new account and leave this one.
3. The account is read-only. Writes through the API answer 403, and
   nothing is sent to the federation except the Move, Updates of the
   actor, Undo, Delete and Reject. Logging in and reading still work.
4. After 45 days the account is deleted. Its address answers 410 with
   a `Tombstone` whose `movedTo` names the new account, and the name is
   never handed out again.

A move cannot be undone. The administrator's account cannot move.

## A Move received here

A `Move` signed by the old account, for an account a user here
follows, is followed when the new account names the old one in
`alsoKnownAs`. The new account is read again from its server, because
the alias was probably added just before the move. The old account is
unfollowed and the user is notified.

A Move sent by the new account (the FEP's pull mode) is not accepted.
Its only proof would be the new account's own `alsoKnownAs`, which
anybody can write, so anybody could take somebody else's followers.
