--  The door to other servers is eight lanes.  A delivery is put in the
--  lane of its destination's host by the rename that takes it to the
--  door, waits in the same lane's room when the peer does not answer,
--  and goes back to the same lane's door when its hour comes.  Controls
--  an earlier release left in the one egress folder and the one
--  deferred folder are moved into their lanes at start, and a move that
--  fails leaves the control where it was until the next sweep.  A
--  delivery of ours that an older release held in rate for a later
--  minute is filed in the running one at start: the flags hold only
--  what comes in.
--
--  Runs against an empty directory given as the only argument.

with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_FS_Test_Hooks;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_IO.V2;
with Stabbypossum_Spool_Validator;

procedure Stabbypossum_Spool_V2_Lanes_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;
   package Q renames Stabbypossum_Spool_Helpers;

   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Durable.Publication_Status;
   use type Q.V2_Lane;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Generation : constant String := "1788361234567800-000";
   Now_Us : constant Q.V2_Timestamp := Durable.Current_Unix_Microseconds;
   Failures : Natural := 0;

   --  Two servers in two lanes.  The first is written as a peer may
   --  write it, capitals and a port; its lane is its host's.
   First_Inbox  : constant String := "https://Lane-One.Example:8443/inbox";
   First_Lane   : constant Q.V2_Lane := Q.V2_Lane_Of_Host ("lane-one.example");

   function Second_Host return String is
   begin
      for N in 1 .. 64 loop
         declare
            Host : constant String :=
              "lane-" & Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Left)
              & ".example";
         begin
            if Q.V2_Lane_Of_Host (Host) /= First_Lane then
               return Host;
            end if;
         end;
      end loop;
      return "";
   end Second_Host;

   Second_Lane : constant Q.V2_Lane := Q.V2_Lane_Of_Host (Second_Host);

   procedure Check (OK : Boolean; Name : String) is
   begin
      if not OK then
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failures := Failures + 1;
      end if;
   end Check;

   Partition_Root : constant String :=
     Ada.Directories.Compose (Ada.Directories.Compose (Base, "spool"), "p-g");

   --  The path of the control file named Name under Folder of the
   --  global partition, or "" when it is not there.
   function Find (Folder : String; Name : String) return String is
      Found : Unbounded_String;

      procedure Walk (Dir : String) is
         use Ada.Directories;
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         if not Exists (Dir) then
            return;
         end if;
         Start_Search (Search, Dir, "");
         while More_Entries (Search) loop
            Get_Next_Entry (Search, Item);
            if Kind (Item) = Directory
              and then Simple_Name (Item) not in "." | ".."
            then
               Walk (Full_Name (Item));
            elsif Kind (Item) = Ordinary_File
              and then Simple_Name (Item) = Name
            then
               Found := To_Unbounded_String (Full_Name (Item));
            end if;
         end loop;
         End_Search (Search);
      end Walk;
   begin
      Walk (Ada.Directories.Compose (Partition_Root, Folder));
      return To_String (Found);
   end Find;

   function Lane_Folder (State : Q.V2_Spool_State) return String is
     (Q.V2_State_Directory_Name (State));

   --  Puts a control back where an earlier release kept it: Old is
   --  "egress" (<shard>/<file>) or "deferred" (<minute>/<shard>/<file>).
   procedure Put_In_Old_Folder (Path : String; Old : String) is
      use Ada.Directories;
      Shard_Dir : constant String := Containing_Directory (Path);
      Shard     : constant String := Simple_Name (Shard_Dir);
      Target_Dir : constant String :=
        (if Old = "egress"
         then Compose (Compose (Partition_Root, Old), Shard)
         else Compose
           (Compose (Compose (Partition_Root, Old),
                     Simple_Name (Containing_Directory (Shard_Dir))),
            Shard));
   begin
      Create_Path (Target_Dir);
      Rename (Path, Compose (Target_Dir, Simple_Name (Path)));
   end Put_In_Old_Folder;

   Queue : Durable.Queue_Handle;
   Opened : Durable.Open_Status;
   Published : Durable.Publication_Status;
   Claimed : Durable.Business_Claim_Status;
   Completion : Durable.Completion_Status;
   Job : Durable.Claimed_Job;
   Session : Stabbypossum_Sanitizer_Session.Session;
   Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
   Config : Stabbypossum_Server_Config.Server_Config;
   Validated : Stabbypossum_Spool_Validator.Validator_Result;
   First_ID, Second_ID : Unbounded_String;

   procedure Publish (Inbox : String; Tag : String; ID : out Unbounded_String) is
      Data : Value := Create_Object;
      Message : Value := Create_Object;
   begin
      Set_Field (Message, "type", "Create");
      Set_Field (Message, "id", "https://here.example/" & Tag);
      --  As Stabbypossum_Queue_Publisher.Publish_Output writes one.
      Set_Field (Data, "message", Message);
      Set_Field (Data, "p_status", 0);
      Set_Field (Data, "no_retry", False);
      Set_Field (Data, "inbox", Inbox);
      Set_Field (Data, "target_actor", "");
      Set_Field (Data, "keyid", "https://here.example/alice");
      Durable.Publish_Canonical
        (Queue         => Queue,
         Kind          => Stabbypossum_Spool_Envelope_Helpers.Output_Job,
         Principal_UID => "alice",
         Data          => Data,
         Logical_ID    => "",
         Due_Us        => Now_Us,
         Queue_ID      => ID,
         Status        => Published);
      Check (Published = Durable.Published, Tag & " published");
   end Publish;
begin
   if Base = "" then
      Ada.Text_IO.Put_Line ("usage: lanes_selftest <empty-dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Check (Second_Host /= "", "a host in another lane exists");

   Durable.Open_Queue
     (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
      Generation, Now_Us, Queue, Opened);
   Check (Opened = Durable.Queue_Ready, "queue opened");

   Publish (First_Inbox, "lanes-first", First_ID);
   Publish ("https://" & Second_Host & "/inbox", "lanes-second", Second_ID);

   Config.Basedir := To_Unbounded_String (Base);
   Stabbypossum_Sanitizer_Session.Open (Session, Base, Generation);
   for Pass in 1 .. 4 loop
      Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
   end loop;

   --  ready -> egress-k: the lane is the destination's.
   for Pass in 1 .. 2 loop
      Durable.Claim_Next (Queue, Q.V2_Ready, Now_Us, Claimed, Job);
      Check (Claimed = Durable.Job_Ready, "delivery claimed from ready");
      if Claimed = Durable.Job_Ready then
         Check (Durable.Needs_Dispatch (Job), "a delivery is dispatched");
         Durable.Dispatch (Queue, Job, Completion);
         Check (Completion = Durable.Completion_Succeeded, "dispatched");
      end if;
   end loop;
   declare
      First_Name  : constant String := To_String (First_ID) & ".json";
      Second_Name : constant String := To_String (Second_ID) & ".json";
   begin
      Check (Find (Lane_Folder (Q.V2_Egress_Of (First_Lane)), First_Name) /= "",
             "the first delivery is in its host's lane");
      Check (Find (Lane_Folder (Q.V2_Egress_Of (Second_Lane)), Second_Name) /= "",
             "the second delivery is in its host's lane");

      --  egress-k -> deferred-k: the peer did not answer.
      Durable.Claim_Next
        (Queue, Q.V2_Egress_Of (First_Lane), Now_Us, Claimed, Job);
      Check (Claimed = Durable.Job_Ready, "claimed from its lane");
      if Claimed = Durable.Job_Ready then
         Check (Durable.Queue_ID (Job) = To_String (First_ID),
                "the lane holds only its own server's delivery");
         Durable.Defer
           (Queue, Job, Next_Due_Us => Now_Us, Next_Retry_Count => 1,
            Status => Completion);
         Check (Completion = Durable.Completion_Succeeded, "deferred");
      end if;
      Check (Find (Lane_Folder (Q.V2_Deferred_Of (First_Lane)), First_Name)
               /= "",
             "a retry waits in its own lane's room");

      --  deferred-k -> egress-k when its hour has come.
      Stabbypossum_Sanitizer_Session.Promote_One
        (Session, Q.V2_Deferred_Of (First_Lane), Q.V2_Egress_Of (First_Lane),
         Q.V2_Deferred_Due, Now_Us + 120_000_000, Cycle);
      Check (Find (Lane_Folder (Q.V2_Egress_Of (First_Lane)), First_Name)
               /= "",
             "the room's thread puts it back at its lane's door");

      --  The upgrade: one control in the old egress, one in the old
      --  deferred, and the start-up sweep puts each in its lane.
      Durable.Claim_Next
        (Queue, Q.V2_Egress_Of (First_Lane), Now_Us, Claimed, Job);
      if Claimed = Durable.Job_Ready then
         Durable.Defer
           (Queue, Job, Next_Due_Us => Now_Us, Next_Retry_Count => 2,
            Status => Completion);
      end if;
      Put_In_Old_Folder
        (Find (Lane_Folder (Q.V2_Deferred_Of (First_Lane)), First_Name),
         "deferred");
      Put_In_Old_Folder
        (Find (Lane_Folder (Q.V2_Egress_Of (Second_Lane)), Second_Name),
         "egress");
      Check (Find ("deferred", First_Name) /= ""
               and then Find ("egress", Second_Name) /= "",
             "the controls sit in the old folders");

      --  A move that fails leaves the control where it was.
      Stabbypossum_FS_Test_Hooks.Arm (Stabbypossum_FS_Test_Hooks.Before_Rename);
      Stabbypossum_Spool_IO.V2.Move_Old_Door_Into_Lanes (Base, Generation);
      Stabbypossum_FS_Test_Hooks.Reset;
      Check ((Find ("deferred", First_Name) /= "")
               or else (Find ("egress", Second_Name) /= ""),
             "a failed move leaves its control in the old folder");

      Stabbypossum_Spool_IO.V2.Normalize_Layout (Base, Generation, Now_Us);
      Check (Find ("deferred", First_Name) = ""
               and then Find ("egress", Second_Name) = "",
             "nothing is left in the old folders");
      Check (not Ada.Directories.Exists
               (Ada.Directories.Compose (Partition_Root, "egress"))
             and then not Ada.Directories.Exists
               (Ada.Directories.Compose (Partition_Root, "deferred")),
             "the old folders are gone");
      Check (Find (Lane_Folder (Q.V2_Deferred_Of (First_Lane)), First_Name)
               /= "",
             "the old deferred control waits in its lane's room");
      Check (Find (Lane_Folder (Q.V2_Egress_Of (Second_Lane)), Second_Name)
               /= "",
             "the old egress control is at its lane's door");

      --  And it is delivered from there: its lane's thread takes it.
      Durable.Claim_Next
        (Queue, Q.V2_Egress_Of (Second_Lane), Now_Us, Claimed, Job);
      Check (Claimed = Durable.Job_Ready, "the moved control is claimed");
      if Claimed = Durable.Job_Ready then
         Durable.Finish (Queue, Job, Completion);
         Check (Completion = Durable.Completion_Succeeded,
                "the moved control is sent");
      end if;
   end;

   --  Held in rate for two hours from now by an older release: at start
   --  it is filed in the running minute.
   declare
      use Ada.Directories;
      Held_ID : Unbounded_String;

      function Bucket (Us : Q.V2_Timestamp) return String is
         use type Ada.Calendar.Time;
         Image : constant String := Ada.Calendar.Formatting.Image
           (Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0)
              + Duration (Us / 1_000_000), Time_Zone => 0);
      begin
         return Image (1 .. 4) & Image (6 .. 7) & Image (9 .. 10) & "T"
           & Image (12 .. 13) & Image (15 .. 16) & "Z";
      end Bucket;
   begin
      Publish ("https://" & Second_Host & "/inbox", "lanes-held", Held_ID);
      for Pass in 1 .. 4 loop
         Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
         Stabbypossum_Sanitizer_Session.Validate_One
           (Session, Config, Now_Us, Cycle, Validated);
      end loop;
      declare
         Name  : constant String := To_String (Held_ID) & ".json";
         Ready : constant String := Find (Lane_Folder (Q.V2_Ready), Name);
         Later : constant String :=
           Compose (Compose (Compose (Partition_Root,
                                      Lane_Folder (Q.V2_Rate)),
                             Bucket (Now_Us + 7_200_000_000)),
                    Simple_Name (Containing_Directory (Ready)));
      begin
         Check (Ready /= "", "the held delivery is ready");
         if Ready /= "" then
            Create_Path (Later);
            Rename (Ready, Compose (Later, Name));
            Stabbypossum_Spool_IO.V2.Normalize_Layout (Base, Generation, Now_Us);
            Check (Find (Lane_Folder (Q.V2_Rate), Name) /= ""
                     and then Ada.Strings.Fixed.Index
                       (Find (Lane_Folder (Q.V2_Rate), Name),
                        "/" & Bucket (Now_Us) & "/") > 0,
                   "a delivery held for a later minute is filed in the running one");
         end if;
      end;
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("lanes self-test ok");
   else
      Ada.Text_IO.Put_Line ("lanes self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Spool_V2_Lanes_Selftest;
