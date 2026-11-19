--  A step whose outcome cannot be confirmed is rolled back.
--
--  The spool is its folders.  A rename that is done but cannot be
--  confirmed is undone: the control goes back to the folder it came from
--  and the step is redone.  The partition used to be shut until a
--  restart.
--
--  Runs against an empty directory given as the only argument.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_FS_Test_Hooks;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Sanitizer;
with Stabbypossum_Spool_Validator;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;

procedure Stabbypossum_Spool_V2_Heal_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;
   package Q renames Stabbypossum_Spool_Helpers;

   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Durable.Publication_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Generation : constant String := "1788361234567800-000";
   Now_Us : constant Q.V2_Timestamp := Durable.Current_Unix_Microseconds;
   Reason : constant String := "dns-unresolved mastodon.uno";
   Logical_ID : constant String :=
     GNAT.SHA256.Digest (String'("heal-selftest"));
   Failures : Natural := 0;

   procedure Check (OK : Boolean; Name : String) is
   begin
      if not OK then
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failures := Failures + 1;
      end if;
   end Check;

   --  How many control files under Root sit in a folder called Folder
   --  and contain Text.
   function Files_With
     (Root : String; Folder : String; Text : String) return Natural
   is
      Found : Natural := 0;

      procedure Walk (Dir : String; Inside : Boolean) is
         use Ada.Directories;
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         Start_Search (Search, Dir, "");
         while More_Entries (Search) loop
            Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Simple_Name (Item);
            begin
               if Kind (Item) = Directory and then Name /= "."
                 and then Name /= ".."
               then
                  Walk (Full_Name (Item), Inside or else Name = Folder);
               elsif Kind (Item) = Ordinary_File and then Inside
                 and then Ada.Strings.Fixed.Tail (Name, 5) = ".json"
               then
                  declare
                     File : Ada.Text_IO.File_Type;
                     All_Text : Unbounded_String;
                  begin
                     Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Full_Name (Item));
                     while not Ada.Text_IO.End_Of_File (File) loop
                        Append (All_Text, Ada.Text_IO.Get_Line (File));
                     end loop;
                     Ada.Text_IO.Close (File);
                     if Index (All_Text, Text) /= 0 then
                        Found := Found + 1;
                     end if;
                  end;
               end if;
            end;
         end loop;
         End_Search (Search);
      end Walk;
   begin
      Walk (Root, False);
      return Found;
   end Files_With;

   Queue : Durable.Queue_Handle;
   Opened : Durable.Open_Status;
   Published : Durable.Publication_Status;
   Claimed : Durable.Business_Claim_Status;
   Completion : Durable.Completion_Status;
   Physical_ID : Unbounded_String;
   Job : Durable.Claimed_Job;
   Session : Stabbypossum_Sanitizer_Session.Session;
   Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
   Config : Stabbypossum_Server_Config.Server_Config;
   Sanitized : Stabbypossum_Spool_Sanitizer.Sanitizer_Result;
   Validated : Stabbypossum_Spool_Validator.Validator_Result;
   pragma Unreferenced (Sanitized);
begin
   if Base = "" then
      Ada.Text_IO.Put_Line ("usage: heal_selftest <empty-dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   Durable.Open_Queue
     (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
      Generation, Now_Us, Queue, Opened);
   Check (Opened = Durable.Queue_Ready, "queue opened");

   Durable.Publish_Canonical
     (Queue         => Queue,
      Kind          => Stabbypossum_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job,
      Principal_UID => "",
      Data          => Create_Object,
      Logical_ID    => Logical_ID,
      Due_Us        => Now_Us,
      Queue_ID      => Physical_ID,
      Status        => Published);
   Check (Published = Durable.Published, "work published");

   --  A control enters by tmp and reaches ready through the workers
   --  that run in the server: route, then validate.
   Config.Basedir := To_Unbounded_String (Base);
   Stabbypossum_Sanitizer_Session.Open (Session, Base, Generation);
   for Pass in 1 .. 3 loop
      Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
   end loop;

   Durable.Claim_Next (Queue, Q.V2_Ready, Now_Us, Claimed, Job);
   Check (Claimed = Durable.Job_Ready, "work claimed from ready");

   --  The worker defers it, and the rename into deferred is done but
   --  cannot be confirmed.
   Stabbypossum_FS_Test_Hooks.Arm (Stabbypossum_FS_Test_Hooks.After_Rename, 2);
   Durable.Defer
     (Queue, Job, Next_Due_Us => Now_Us, Next_Retry_Count => 11,
      Status => Completion, Remote => True, Last_Error => Reason);
   Stabbypossum_FS_Test_Hooks.Reset;
   Check (Completion /= Durable.Completion_Succeeded,
          "an unconfirmed rename is not reported as done");

   --  The rename was done but not confirmed: it is rolled back, so the
   --  control is in ready and only there, and the same queue takes it
   --  again to redo the step.
   Check (Files_With (Base, "ready", "rss_hashtag_poll") = 1,
          "the control is back in ready");
   Check (Files_With
            (Base,
             Q.V2_State_Directory_Name
               (Q.V2_Deferred_Of
                  (Stabbypossum_Spool_Envelope.V2.Lane_Of_Destination
                     (Stabbypossum_Spool_Envelope.V2.Host_Of_Last_Error
                        (Reason)))),
             "rss_hashtag_poll") = 0,
          "and nowhere else");
   Durable.Claim_Next (Queue, Q.V2_Ready, Now_Us + 2_000_000, Claimed, Job);
   Check (Claimed = Durable.Job_Ready,
          "the partition still works: the control is claimed again");
   if Claimed = Durable.Job_Ready then
      Durable.Finish (Queue, Job, Completion);
      Check (Completion = Durable.Completion_Succeeded, "work finished");
   end if;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("unconfirmed-step self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("unconfirmed-step self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Spool_V2_Heal_Selftest;
