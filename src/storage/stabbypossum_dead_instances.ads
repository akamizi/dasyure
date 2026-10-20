--  The instances that stopped answering, kept so we stop calling them.
--
--  One file per host, MD5 of the normalized host as the name, the way
--  auto-block and reputation are kept.  The folder is the state:
--
--    dead-instance/suspect/<md5>.json  failing, not for long enough yet
--    dead-instance/dead/<md5>.json     failing for the threshold or more
--
--  Only ActivityPub traffic counts and only ActivityPub traffic is held
--  back: a blog feed or a webhook that is down for a weekend is none of
--  this register's business.  A failure is the remote's own (no name,
--  no connection, TLS, timeout, 408/429/5xx); any other answer, a 404
--  or a 403 included, is a machine that is there, and ends a suspicion.
--
--  A dead host comes back on a signed activity from it, on an
--  administrator's word, or on a weekly nodeinfo that says it speaks
--  ActivityPub.  Death is not a penalty: nothing here is read by tarpit,
--  block or reputation.
with Ada.Strings.Unbounded;

with Stabbypossum_Sweep_Schedule;

package Stabbypossum_Dead_Instances is

   --  Set once at startup; until then nothing is dead and nothing is
   --  recorded.
   procedure Configure (Base : String; Days : Natural);

   --  The normalized host of a URL or of a bare host.
   function Host_Of (URL_Or_Host : String) return String;

   function Is_Dead (URL_Or_Host : String) return Boolean;

   --  The remote failed for its own reason.  Opens or extends a
   --  suspicion, and declares the host dead once it is old enough.
   procedure Record_Failure (URL : String; Reason : String);

   --  The remote answered: a suspicion ends.  A dead host is not raised
   --  by this; only the three ways named above raise it.
   procedure Record_Answer (URL : String);

   --  True when the host was dead and no longer is.
   function Resurrect (URL_Or_Host : String; Cause : String) return Boolean;

   --  An administrator's word, effective at once.
   function Declare_Dead (URL_Or_Host : String; Cause : String) return Boolean;

   type Dead_Host is record
      Host      : Ada.Strings.Unbounded.Unbounded_String;
      --  Host with its port, as first seen: where the probe knocks.
      Authority : Ada.Strings.Unbounded.Unbounded_String;
      Reason    : Ada.Strings.Unbounded.Unbounded_String;
      Since     : Natural := 0;
      Failures  : Natural := 0;
   end record;

   --  False when the register could not be read completely.
   function Scan_Dead
     (Process : not null access procedure (Item : Dead_Host)) return Boolean;

   --  At most once per host per day, so a dead host costs one line a day
   --  however much was meant for it.
   function Should_Log_Drop (Host : String) return Boolean;

   --  Task-local: lets this task reach a dead host.  Verifying a signed
   --  activity from a dead host needs its key, and the activity is what
   --  raises it.
   procedure Set_Bypass (On : Boolean);
   function Bypassed return Boolean;

   function Seconds_Since_Probe return Stabbypossum_Sweep_Schedule.Clock_Seconds;
   procedure Note_Probe;

end Stabbypossum_Dead_Instances;
