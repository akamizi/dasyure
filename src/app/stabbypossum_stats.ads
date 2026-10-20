--  What happened, counted by the hour, for the administrator's Stats page.
--
--  Every info, warn and error line the log writes is counted under its
--  level, context, event and reason, so a new log line is a new row
--  without touching this file.  Three counts are per remote host: what
--  came in, what came in again (the same activity to the same inbox,
--  among the last few thousand), and what failed going out.
--
--  The hour being counted lives in memory and is written every few
--  minutes to stats/YYYYMMDD/HH.txt under the data directory, replaced
--  whole; a restart reads it back and goes on.  Seven days are kept.
--  Only the standard library is used: the log is built into small
--  programs that have nothing else.
with Ada.Calendar;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Strings.Hash;

package Stabbypossum_Stats is

   type Host_Kind is (Inbound, Duplicate, Outbound_Failed);

   Retention_Days : constant := 7;
   Flush_Seconds  : constant := 300.0;

   --  Set once at startup; until then nothing is counted.
   procedure Configure (Base : String);

   --  One log line.  Never raises: counting must not break logging.
   procedure Count_Event (Level, Context, Event, Reason : String);

   --  An activity accepted at Inbox from Host.  It also counts as a
   --  duplicate when the same activity already came to the same inbox.
   procedure Count_Inbound (Host, Activity_ID, Inbox : String);

   procedure Count_Host (Kind : Host_Kind; Host : String);

   --  Write the hour being counted, and the one before if it is not on
   --  disk yet; remove what is older than Retention_Days.
   function Flush return Boolean;

   package Count_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Natural,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   type Host_Counts is array (Host_Kind) of Count_Maps.Map;

   type Hour_Counts is record
      Events : Count_Maps.Map;
      Hosts  : Host_Counts;
   end record;

   --  "YYYYMMDDHH", UTC.
   function Hour_Stamp (T : Ada.Calendar.Time) return String;

   --  "level|context|event|reason", the key of Hour_Counts.Events.
   function Event_Key (Level, Context, Event, Reason : String) return String;

   --  The counts of one hour: from memory while it is being counted,
   --  from its file afterwards, empty when there is neither.
   function Read_Hour (Stamp : String) return Hour_Counts;

   function Started_At return Ada.Calendar.Time;

   --  For the selftest: the file an hour is kept in.
   function Hour_Path (Base, Stamp : String) return String;

   --  For the selftest: the file format, both ways.
   function Image (Counts : Hour_Counts) return String;
   function Parse (Text : String) return Hour_Counts;

end Stabbypossum_Stats;
