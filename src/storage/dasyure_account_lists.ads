with Ada.Strings.Unbounded;

with Dasyure_JSON;
with Dasyure_Server_Config;
with Dasyure_Storage;

--  The account lists a reader can take away and bring back: who
--  follows them, whom they follow, whom they muted and whom they
--  blocked.  The files are Mastodon's, so a list moves between
--  Dasyure, Mastodon and GoToSocial as it is.  Muted and blocked
--  are read off the reader's remote policy table, and both come back
--  in as "block" rows.  The table itself goes out as it is, as
--  policy.csv, and does not come back in.
package Dasyure_Account_Lists is

   type List_Kind is (Followers, Following, Muted, Blocked, Policy);

   --  The name in the address and in the file: "followers.csv" is
   --  Followers.  Found is False for any other name.
   procedure Resolve
     (Name  : String;
      Found : out Boolean;
      Kind  : out List_Kind);

   function Name (Kind : List_Kind) return String;

   --  Followers cannot be brought back: nobody can be made to follow.
   function Importable (Kind : List_Kind) return Boolean is
     (Kind not in Followers | Policy);

   --  The list as Mastodon writes it, sorted, one account per line.
   --  Following carries Mastodon's header and "Show boosts"; Muted is
   --  the "Client Mute" rows, Blocked every other row with a maximum of
   --  0.  Policy is the whole table: account, reason, latency in
   --  seconds, maximum, period and whether the row is resurrected.
   function Export
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Kind   : List_Kind) return String;

   --  One line of an imported list, as the worker runs it: the account
   --  is found -- by WebFinger for a handle, directly for an address --
   --  and followed, muted or blocked the way the buttons of a profile
   --  do it.  An account already followed, or asked, is not asked
   --  again.  Imported and Refused are written into the batch for the
   --  settings page to count; Retry is left to the spool.
   type Import_Outcome is (Imported, Refused, Retry);

   function Import_Line
     (Config    : Dasyure_Server_Config.Server_Config;
      User      : Dasyure_Storage.User;
      Operation : String;
      Account   : String;
      Batch     : String) return Import_Outcome;

   --  Where a batch keeps what became of its lines.
   function Batch_Directory
     (User  : Dasyure_Storage.User;
      Batch : String) return String;

   Max_Upload_Bytes : constant := 1_048_576;
   Max_Accounts     : constant := 5_000;

   type Start_Status is
     (Started,            --  every account line is queued
      Not_A_File,         --  nothing was uploaded, or it is empty
      Too_Large,          --  over Max_Upload_Bytes
      Too_Many,           --  over Max_Accounts accounts
      Not_Importable,     --  the followers
      Queue_Failed);      --  some line could not be queued

   --  Read an uploaded list and queue one job per account.  Blank lines
   --  and Mastodon's header are skipped; a line that is not an account
   --  is kept for the page, not queued.  The batch becomes the latest
   --  of its list before the first job is queued, so the page counts
   --  it while it runs.
   function Start_Import
     (User : Dasyure_Storage.User;
      Kind : List_Kind;
      Path : String) return Start_Status;

   --  The latest batch of a list, as the settings page shows it.
   type Import_Summary is record
      Exists     : Boolean := False;
      Created    : Ada.Strings.Unbounded.Unbounded_String;
      Accounts   : Natural := 0;
      Imported   : Natural := 0;
      Failed     : Natural := 0;
      Not_Queued : Natural := 0;
      --  [{"account": ..., "reason": ...}], the first Max_Listed
      Failures   : Dasyure_JSON.Value;
      --  [{"line": n, "text": ...}], the first Max_Listed
      Invalid    : Dasyure_JSON.Value;
      Invalid_Count : Natural := 0;
   end record;

   Max_Listed : constant := 100;

   function Summary
     (User : Dasyure_Storage.User;
      Kind : List_Kind) return Import_Summary;

   --  How an account is written: "user@host" when the actor is known
   --  by name, its address otherwise; "" when it is neither.
   function Account_Address
     (Config : Dasyure_Server_Config.Server_Config;
      Actor  : String) return String;

end Dasyure_Account_Lists;
