--  When a host that keeps failing to answer is taken for dead.
--
--  The first failure opens a suspicion; any real answer ends it (that is
--  the caller's business, not a decision).  A suspicion becomes death only
--  once the first failure is at least the threshold old: a night of
--  maintenance never kills an instance.  A first failure in the future is
--  what a clock moved backwards looks like, and it kills nobody.
--
--  Death is not a penalty.  It only stops us talking to a machine that is
--  not there; tarpit, block and reputation never read it.
package Stabbypossum_Dead_Instance_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Seconds_Per_Day : constant := 24 * 60 * 60;
   Max_Days        : constant := 365;
   Default_Days    : constant := 3;

   subtype Threshold_Days is Positive range 1 .. Max_Days;

   --  Seconds since the epoch, as Stabbypossum_Sweep_Schedule counts them.
   subtype Epoch_Seconds is Long_Long_Integer
     range 0 .. Long_Long_Integer (Natural'Last) * 64;

   type Failure_Step is (Open_Suspect, Extend_Suspect, Declare_Dead);

   --  A configured value of zero, or one past a year, falls back to the
   --  default rather than killing on the first failure or never.
   function Effective_Days (Configured : Natural) return Threshold_Days
     with
       Global => null,
       Post   =>
         (if Configured in Threshold_Days
          then Effective_Days'Result = Configured
          else Effective_Days'Result = Default_Days);

   function Decide_Failure
     (Has_Suspect   : Boolean;
      First_Failure : Epoch_Seconds;
      Now           : Epoch_Seconds;
      Days          : Threshold_Days) return Failure_Step
     with
       Global => null,
       Post   =>
         (if not Has_Suspect then Decide_Failure'Result = Open_Suspect
          elsif Now >= First_Failure
            and then Now - First_Failure
              >= Long_Long_Integer (Days) * Seconds_Per_Day
          then Decide_Failure'Result = Declare_Dead
          else Decide_Failure'Result = Extend_Suspect);

end Stabbypossum_Dead_Instance_Helpers;
