--  Wake-up signals between the spool stages.  Each stage polls its
--  directories with an idle backoff; whoever puts a control in front of a
--  stage signals it, so the control is picked up at once instead of at the
--  end of the current sleep.  A signal that arrives while the stage is
--  busy is kept until its next wait, so nothing is lost.
with Stabbypossum_Spool_Helpers;

package Stabbypossum_Spool_Wakeup is

   --  One folder, one thread, one gate.  The folder a payload lands in
   --  names the thread to wake, so there is nothing to keep in step:
   --  four named stages used to stand for six folders, and a payload
   --  arriving in one of them woke a thread that read the others too.
   subtype Stage is Stabbypossum_Spool_Helpers.V2_Worker_Folder;

   procedure Signal (Which : Stage);

   --  Returns when a signal for Which arrives or Timeout elapses.
   procedure Wait (Which : Stage; Timeout : Duration);

end Stabbypossum_Spool_Wakeup;
