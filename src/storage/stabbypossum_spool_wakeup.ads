--  Wake-up signals between the spool stages.  A stage with nothing to do
--  sleeps; whoever puts a control in front of a stage signals it, so the
--  control is picked up at once.  A signal that arrives while the stage
--  is busy is kept until its next wait, so nothing is lost.
with Stabbypossum_Spool_Helpers;

package Stabbypossum_Spool_Wakeup is

   --  One folder, one thread, one gate.  The folder a payload lands in
   --  names the thread to wake, so there is nothing to keep in step:
   --  four named stages used to stand for six folders, and a payload
   --  arriving in one of them woke a thread that read the others too.
   subtype Stage is Stabbypossum_Spool_Helpers.V2_Worker_Folder;

   procedure Signal (Which : Stage);

   --  Returns when a signal for Which arrives or Timeout elapses.  A
   --  signal given while nobody waits is kept for the next Wait, which
   --  then returns at once: a file that lands after a thread looked at
   --  its folder and before it waits is found on the next look.
   procedure Wait (Which : Stage; Timeout : Duration);

   --  A thread with nothing to do waits for a signal, and looks at its
   --  folder again after this long without one: the net under a file
   --  put in a folder by a step that does not signal, such as the
   --  start-up sweeps.  It looked again after 0.1 s, doubling to 30 s, and
   --  a timed folder every second; on NFS every look is round trips.
   Rescan : constant Duration := 60.0;

   --  How long a timed folder's thread with nothing due waits: until the
   --  next hour it knows of, Next_Due_Us, and never longer than Rescan;
   --  0 for an hour that has come, Rescan when it knows of none (0).
   function Until_Due
     (Next_Due_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Now_Us      : Stabbypossum_Spool_Helpers.V2_Timestamp) return Duration;

end Stabbypossum_Spool_Wakeup;
