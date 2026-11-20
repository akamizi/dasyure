--  Test-only stalls at the filesystem layer: a chosen call blocks for a
--  chosen time, once, so a test can show that one blocked call blocks
--  only the state that made it.
--
--  Disarmed unless a test arms it: Arm, from a selftest, or the
--  environment variable STABBYPOSSUM_FAULT_HANG read by Arm_From_Environment
--  at start-up, a comma-separated list of
--
--      <point>:<match>:<after-seconds>:<hang-seconds>
--
--  where point is list, journal-fsync, journal-write, rename,
--  storage-write, hold (a memory state's worker held on the message it
--  took; match is the state's folder name) or journal-fsync-slow (every
--  fsync after after-seconds is delayed hang-seconds, not only the
--  first), match is
--  a substring of the path the call is about ("" for any), and the call
--  that hangs is the first one at that point, on such a path, at least
--  after-seconds after arming.  Production sets nothing, and then Hang
--  reads one atomic flag and returns.

package Stabbypossum_Fault_Hang is

   type Point is
     (List, Journal_Fsync, Journal_Write, Rename, Storage_Write, Hold,
      Journal_Fsync_Slow);

   Max_Specs : constant := 8;

   procedure Arm
     (At_Point : Point;
      Match    : String;
      After    : Duration;
      Hang_For : Duration);

   procedure Arm_From_Environment;

   procedure Disarm;

   --  Blocks for the armed time if this call is the one; returns at once
   --  otherwise.
   procedure Hang (At_Point : Point; Path : String);

   --  Delays every call at a repeating point (journal-fsync-slow) by the
   --  armed time once its after-seconds have passed; returns at once
   --  otherwise.
   procedure Slow (At_Point : Point; Path : String);

   --  The places a test caps a memory state at, from the environment
   --  variable STABBYPOSSUM_FAULT_CAPS ("tmp=20,egress-3=10"), read once
   --  by the spool's start; 0 when the state is not capped.
   function Cap_Of (State_Name : String) return Natural;

   --  True if this call is the one armed: the caller then fails it, as
   --  the disk would, instead of hanging.  Returns False at once when
   --  nothing is armed.
   function Fails (At_Point : Point; Path : String) return Boolean;

   --  How many armed hangs have started and ended: for the selftest.
   function Started return Natural;
   function Ended return Natural;

end Stabbypossum_Fault_Hang;
