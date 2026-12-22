--  The instances that stopped answering, so we stop calling them.
--
--  A host that fails for its own reason (no name, no connection, TLS,
--  timeout, 408/429/5xx) is a suspect, one file per host under
--  dead-instance/suspect/, MD5 of the normalized host as the name; any
--  other answer, a 404 or a 403 included, is a machine that is there, and
--  ends the suspicion.  A suspicion that lasts the threshold becomes a
--  "Missing Host" row on the instance's table: flag None, origin
--  missing-host, kept until somebody removes it.  Nothing is sent to the
--  host or asked of it, what it sends is stopped, and the nightly pass
--  ends the follows, as for every None.
--
--  Only ActivityPub traffic counts and only ActivityPub traffic is held
--  back: a blog feed or a webhook that is down for a weekend is none of
--  this business.
with Dasyure_Server_Config;

package Dasyure_Dead_Instances is

   --  Set once at startup; until then nothing is dead and nothing is
   --  recorded.
   procedure Configure (Base : String; Days : Natural);

   --  The register this replaced kept a folder of dead hosts: each gets
   --  its "Missing Host" row, unless it has a row already, and the folder
   --  goes.  Run once at startup, after Configure.
   procedure Migrate (Config : Dasyure_Server_Config.Server_Config);

   --  The normalized host of a URL or of a bare host.
   function Host_Of (URL_Or_Host : String) return String;

   --  The host has a standing "Missing Host" row.
   function Is_Dead (URL_Or_Host : String) return Boolean;

   --  The remote failed for its own reason.  Opens or extends a
   --  suspicion, and writes the row once it is old enough.
   procedure Record_Failure (URL : String; Reason : String);

   --  The remote answered: a suspicion ends.  A row is not removed by
   --  this; only somebody removing it does.
   procedure Record_Answer (URL : String);

   --  At most once per host per day, so a missing host costs one line a
   --  day however much was meant for it.
   function Should_Log_Drop (Host : String) return Boolean;

   --  Task-local: lets this task reach a missing host.  Verifying a
   --  signed activity from it needs its key.
   procedure Set_Bypass (On : Boolean);
   function Bypassed return Boolean;

   --  Task-local: what this task's requests meet is not recorded, here
   --  nor in the recent timeouts the lanes read, and no lock is taken
   --  for it.  Audience's doors set it: best
   --  effort holds nothing against a server (doc/audience.md).
   procedure Set_Unrecorded (On : Boolean);
   function Unrecorded return Boolean;

end Dasyure_Dead_Instances;
