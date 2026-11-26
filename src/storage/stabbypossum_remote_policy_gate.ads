--  Where the remote policy table meets the spool.  validation asks what
--  to do with a cleaned payload, and rate asks whether one of its
--  payloads may go on.  The decisions themselves are proved in
--  Stabbypossum_Remote_Policy; this reads the rows, the votes and the
--  counts they are taken on.
--
--  Which rows apply:
--
--    from a peer, as it arrived   the row on its instance, the
--                                 Bayesian score, and the reader's
--                                 row on the sender when it came to
--                                 one inbox
--    a copy for one reader        that reader's row on the sender
--    ours, going out              the row on the target's instance and
--                                 the author's row on the target, the
--                                 same rules as coming in, counted on
--                                 counters of their own
--
--  When both an instance row and an account row apply, the instance's
--  numbers hold; the account's row counts only if it is a block.
--
--  The instance is asked once, on the payload as it arrived: the copies
--  made from it for each reader have already waited for it.
with Stabbypossum_JSON;
with Stabbypossum_Remote_Policy;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Envelope_Helpers;

package Stabbypossum_Remote_Policy_Gate is

   type Verdict is record
      Action   : Stabbypossum_Remote_Policy.Gate_Action :=
        Stabbypossum_Remote_Policy.Pass;
      --  For Hold: the hour to ask again, in microseconds.
      Until_Us : Long_Long_Integer := 0;
      --  For a Stop in rate: it waited past its rule's expiry (where
      --  False, the rule is a block), how long it waited there and the
      --  expiry, in seconds.
      Expired  : Boolean := False;
      Waited_S : Natural := 0;
      Expiry_S : Natural := 0;
   end record;

   --  What rate leaves in a payload, under "rate": since_us, when it
   --  first came to rate, and counted, once rate has counted it in its
   --  window.  A payload from before these existed has neither: it has
   --  waited out its latency already, and its time in rate is reckoned
   --  from there.
   function Rate_Counted (Data : Stabbypossum_JSON.Value) return Boolean;
   procedure Mark_Rate_Since
     (Data : in out Stabbypossum_JSON.Value; Now_Us : Long_Long_Integer);
   procedure Mark_Counted (Data : in out Stabbypossum_JSON.Value);

   --  The hour a payload is filed under in tarpit for an hour Until_Us
   --  to wait to: the start of the next whole minute at or after it.
   --  tarpit files by the minute and takes a minute's folder as due once
   --  that minute has begun, so a payload filed for a time inside the
   --  current minute came back at once, was held again for the same
   --  time, and turned until the minute ended -- about a thousand times.
   --  Rounded up, its folder is never the minute already running.
   Minute_Us : constant := 60_000_000;
   function Tarpit_Due (Until_Us : Long_Long_Integer) return Long_Long_Integer is
     (if Until_Us <= 0 then Minute_Us
      else (Until_Us + Minute_Us - 1) / Minute_Us * Minute_Us);

   function At_Validation
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Kind       : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Source     : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      UID        : String;
      Key_ID     : String;
      Data       : Stabbypossum_JSON.Value;
      Created_Us : Long_Long_Integer;
      Now_Us     : Long_Long_Integer) return Verdict;

   --  The rule on what UID sends to Actor: a block when the actor's
   --  instance (unless With_Instance is False) or UID's row on the actor
   --  is None, else no rule at all -- the flags hold only what comes in.
   function Outbound_Rule
     (Config        : Stabbypossum_Server_Config.Server_Config;
      UID           : String;
      Actor         : String;
      With_Instance : Boolean := True) return Stabbypossum_Remote_Policy.Limit;

   --  Pass means it has been counted and goes on: to tarpit until
   --  Until_Us when its latency is not over yet, else to ready.  Only the
   --  rate worker calls this, and it is one task: the counts have one
   --  writer.
   function At_Rate
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Kind       : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Source     : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      UID        : String;
      Key_ID     : String;
      Data       : Stabbypossum_JSON.Value;
      Created_Us : Long_Long_Integer;
      Now_Us     : Long_Long_Integer) return Verdict;

end Stabbypossum_Remote_Policy_Gate;
