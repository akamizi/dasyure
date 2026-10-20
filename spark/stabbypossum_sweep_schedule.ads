--  When the periodic sweeps are next due.
--
--  The time of the last sweep is kept on disk, not counted from process
--  start: a server restarted more often than the interval would
--  otherwise never sweep at all, and the interval here is a day, while
--  a deploy can come every few minutes.  A server that was off for a
--  week sweeps when it comes back, which is right -- the longer it was
--  away, the staler the lists it is holding.
--
--  Seconds against seconds, so the one piece of arithmetic worth
--  stating can be: a clock corrected backwards must not read as a sweep
--  that happened in the future, because that would push the next one
--  away for as long as the correction, and these sweeps are the only
--  road back for an instance we are holding at arm's length.
package Stabbypossum_Sweep_Schedule
  with SPARK_Mode
is
   pragma Pure;

   Max_Interval : constant := 30 * 24 * 60 * 60;

   subtype Interval_Seconds is Positive range 1 .. Max_Interval;
   subtype Clock_Seconds is Natural range 0 .. Natural'Last - Max_Interval;

   --  Seconds since the epoch, wide enough to stay honest well past any
   --  date this will run on.
   subtype Epoch_Seconds is Long_Long_Integer
     range 0 .. Long_Long_Integer (Natural'Last) * 64;

   Daily  : constant Interval_Seconds := 24 * 60 * 60;
   Weekly : constant Interval_Seconds := 7 * 24 * 60 * 60;

   --  Zero when To is not after From, which is what a clock moved
   --  backwards looks like; capped, because a marker from a machine
   --  whose date was wildly wrong must not overflow the comparison.
   function Elapsed (From : Epoch_Seconds; To : Epoch_Seconds)
      return Clock_Seconds
     with
       Global => null,
       Post   =>
         (if To <= From then Elapsed'Result = 0
          elsif To - From >= Epoch_Seconds (Clock_Seconds'Last)
          then Elapsed'Result = Clock_Seconds'Last
          else Epoch_Seconds (Elapsed'Result) = To - From);

   function Is_Due (Since : Clock_Seconds; Every : Interval_Seconds)
      return Boolean
     with Global => null;

end Stabbypossum_Sweep_Schedule;
