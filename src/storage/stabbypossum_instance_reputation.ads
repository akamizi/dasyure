--  What the people here think of a remote instance, and nothing else.
--
--  One file per host, the way instance-health, auto-block and
--  opaque-instance already are, holding who liked and who disliked
--  rather than how many did:
--
--     { "schema": 1, "host": "example.social",
--       "likes":    { "uriel": 12, "ada": 3 },
--       "dislikes": { "uriel": 2, "bob": 1 },
--       "since": 1790058000 }
--
--  Per user and not per total, because two things need it.  An undo
--  has to be exact -- a reader who withdraws one of five dislikes is
--  still a dislikinger -- and a count cannot say who is withdrawing
--  what.  And the tarpit asks how many *different* people objected,
--  which is the number of keys and cannot be recovered from a sum.
--
--  Everything else is derived, so there is no denormalised total that
--  can drift away from the thing it totals.
with Stabbypossum_Server_Config;
with Stabbypossum_Tarpit_Policy;

package Stabbypossum_Instance_Reputation is

   type Vote_Kind is (Liked, Disliked);

   --  Record or withdraw one reader's opinion of one object from this
   --  host.  Idempotent in the direction that matters: voting twice on
   --  the same object is the caller's business to prevent, and the
   --  cache it keeps for lighting up the button already does.
   function Vote
     (Base : String;
      Host : String;
      UID  : String;
      Kind : Vote_Kind;
      Undo : Boolean) return Boolean;

   --  Everything the tarpit needs about this sender, assembled in one
   --  place: the counters from here, the base rate from the federation
   --  as a whole, opacity from the prober, and the size of the
   --  community the host is judged against.
   function Standing
     (Base        : String;
      Host        : String;
      Local_Users : Natural;
      Opaque      : Boolean)
      return Stabbypossum_Tarpit_Policy.Sender_Standing;

   --  Recompute every host's file from the user caches, and return how
   --  many hosts were written.
   --
   --  The caches under user/<uid>/admire and user/<uid>/dislike are the
   --  truth: they hold exactly what is liked and disliked right now,
   --  because a vote adds an entry and an undo removes it. Reputation
   --  is a view of them, kept materialised only because reception
   --  cannot afford to derive it.
   --
   --  Which makes this idempotent by construction. It does not import
   --  and it does not add; it recomputes, so running it twice is the
   --  same as running it once, and running it after months of ordinary
   --  voting produces exactly what the incremental writes produced. It
   --  is a repair as much as a migration.
   function Rebuild
     (Config : Stabbypossum_Server_Config.Server_Config) return Natural;

   --  Whether the rebuild above has ever run to completion at this
   --  schema.  Asked instead of "does the directory exist", because
   --  the directory is also created by the first ordinary vote -- and
   --  a single vote arriving before the first restart would have made
   --  the instance look migrated while sixty-five hosts of history sat
   --  unread, permanently, with the base rate computed from the one
   --  host that got in.
   --
   --  A marker can only be wrong in the safe direction: losing it
   --  costs one recomputation of something that recomputes to the same
   --  answer.
   function Rebuild_Needed
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;

   --  How often a reaction anywhere in the federation is a dislike.
   --  This is the prior: a host nobody has reacted to is assumed to
   --  look like everybody else, and this is what everybody else looks
   --  like.  Scanned across every host and cached, because reception
   --  asks for it and reception is not the place to read 455 files.
   function Base_Rate
     (Base : String) return Stabbypossum_Tarpit_Policy.Basis_Points;

end Stabbypossum_Instance_Reputation;
