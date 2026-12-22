--  The servers a public post goes to beyond the social network
--  (doc/audience.md).  Three folders under basedir/audience, one file
--  per server, named after its host and holding its shared inbox:
--
--    active/  took the last copy sent to it; at most Active_Max
--    new/     met, never tried; the file's time is when it was met
--    failed/  refused or did not answer; the file's time is when
--
--  A server is in one of them.  Nothing else is kept: no shared file,
--  no list in memory.

with Dasyure_JSON;
with Dasyure_Server_Config;

package Dasyure_Audience is

   Active_Max : constant := 1024;
   Known_Max  : constant := 4096;

   --  A shared inbox seen on an actor we fetched: its server is met,
   --  unless it is already in one of the three folders or is this one.
   --  Only a shared inbox on the host we fetched the actor from, whose
   --  document's id is on that host too, counts: a server does not name
   --  another server's inbox.  A stat or three and one write, as it runs
   --  on the thread that fetched the actor; the bound on the known is
   --  kept by the doors (Recipients).
   procedure Meet
     (Config       : Dasyure_Server_Config.Server_Config;
      Fetched      : String;
      Actor        : String;
      Shared_Inbox : String);

   --  What a server did with the copy audience sent to Inbox: Accepted
   --  moves it to active/ while there is room, a refusal or no answer
   --  moves it to failed/ with the time of it.
   procedure Note_Answer
     (Config   : Dasyure_Server_Config.Server_Config;
      Inbox    : String;
      Accepted : Boolean);

   --  The host of URL as audience names it: lower case letters, digits,
   --  dots and dashes, or "" for anything else.  What "reached" holds.
   function Host (URL : String) return String;

   --  The shared inboxes one public post goes to: every server of
   --  active/, then, while fewer than Active_Max are counted, those of
   --  new/ met longest ago, then those of failed/ that failed longest
   --  ago.  Never this server, a host in Reached (a JSON array of the
   --  hosts the social network already sends to), or a server with a
   --  None row.  Of those, only the servers behind Door (0 .. 3: lanes
   --  2k and 2k+1, by the host), or all of them when Door is negative;
   --  the Active_Max are counted over the four doors, by name, so a
   --  door reads the files and rows of its own servers only.  Door 0
   --  (or all) first keeps the known within Known_Max.  A JSON array of
   --  inbox URLs.
   function Recipients
     (Config  : Dasyure_Server_Config.Server_Config;
      Reached : Dasyure_JSON.Value;
      Door    : Integer := -1) return Dasyure_JSON.Value
     with Pre => Door <= 3;
end Dasyure_Audience;
