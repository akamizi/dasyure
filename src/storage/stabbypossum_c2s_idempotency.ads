--  The identity of a C2S request (doc/spool-memory.md, "Every publication
--  has a logical identity"): a client that sends its request again, after
--  a 429 or a lost answer, gets the first answer instead of a second
--  post.  The identity is the Mastodon Idempotency-Key header, scoped to
--  the account, or, without it and when server.json asks for it
--  (c2s_derived_idempotency, default true), one derived from the account
--  and the request.
--
--  One marker per identity, spool/c2s-idempotency/<uid>/<key>:
--    "pending <generation>"           a request of this process is under
--                                     way: a second one is told to try
--                                     again; of a process gone, nothing;
--    "done <status id> <until-us>"    the request made that status: a
--                                     second one before until is answered
--                                     with it; after, nothing.
--  A done marker is kept an hour after its request ended, and before it
--  is written, its expiry entry spool/c2s-expiry/<YYYYMMDDTHH>/<uid>.<key>
--  is: the maintenance task removes what expired from those entries only,
--  never by reading every marker, and never at start-up.

with Ada.Strings.Unbounded;

package Stabbypossum_C2S_Idempotency is

   --  How long a done identity is kept after its request ended.
   Keep_For_Us : constant := 3_600_000_000;

   --  The identity of a request: from the header if any, else derived if
   --  Derive, else "" (none).
   function Identity
     (UID         : String;
      Header_Key  : String;
      Method      : String;
      Path        : String;
      Body_Text   : String;
      Derive      : Boolean) return String;

   type Decision is (Fresh, In_Flight, Done, No_Identity);

   --  Takes the identity for this request, or says whose it is.  Done:
   --  Made is the status id the first request made.  Fresh: the marker now
   --  holds this process's pending text; Finish or Abandon must follow.
   procedure Reserve
     (Base       : String;
      Generation : String;
      UID        : String;
      Key        : String;
      Result     : out Decision;
      Made       : out Ada.Strings.Unbounded.Unbounded_String);

   --  The request made Status_ID: kept an hour.  If its expiry entry
   --  cannot be written the marker goes instead (never a done marker
   --  without its entry).
   procedure Finish
     (Base       : String;
      Generation : String;
      UID        : String;
      Key        : String;
      Status_ID  : String;
      Now_Us     : Long_Long_Integer);

   --  The request made nothing: its marker goes, if it is still ours.
   procedure Abandon
     (Base       : String;
      Generation : String;
      UID        : String;
      Key        : String);

   --  The maintenance task's sweep: every expiry hour that is over,
   --  oldest first, in passes of at most a second of work with a second's
   --  pause between, until none is left.  Removed counts the markers.
   procedure Sweep
     (Base       : String;
      Generation : String;
      Now_Us     : Long_Long_Integer;
      Removed    : out Natural);

end Stabbypossum_C2S_Idempotency;
