--  Whether the job this task is running failed because another server
--  could not be reached, and why.
--
--  A job that talks to a remote machine and fails for the remote's
--  reason -- its name does not resolve, it refuses or drops the
--  connection, it times out, it answers 5xx, 408 or 429 -- is waiting
--  for that machine, not broken.  The outbound HTTP layer notes it
--  here, for the task it runs in; the worker clears the note before a
--  job and reads it after, and a job that failed with a note waits in
--  deferred instead of being given up.
--
--  A refusal that is the remote's answer (404, 410, 403) is not noted:
--  that job is done.
package Stabbypossum_Remote_Failure is

   Max_Reason_Length : constant := 200;

   --  Forget whatever an earlier job of this task noted.
   procedure Clear;

   --  Reason is short and fixed ("dns-unresolved", "timeout",
   --  "http-503"...); Host is the machine that did not answer.  The
   --  last note of a job is the one kept.
   procedure Note (Reason : String; Host : String);

   function Noted return Boolean;

   --  The remote is a dead instance and was not asked.  It changes no
   --  retry, as Noted does: it only says that giving up the job is the
   --  remote's doing, a warning and not an error.
   procedure Note_Not_Contacted;
   function Not_Contacted return Boolean;

   --  "<reason> <host>", at most Max_Reason_Length characters, printable
   --  ASCII; "" when nothing was noted.
   function Reason return String;

   --  Is an HTTP status the remote's temporary trouble?
   function Transient_Status (Status : Natural) return Boolean is
     (Status in 408 | 429 | 500 .. 599);

end Stabbypossum_Remote_Failure;
