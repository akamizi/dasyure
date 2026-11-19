--  One filesystem call that hangs, as one on a stuck NFS server does,
--  stops only the work that waits for it.  A receipt's rename held for
--  30 s, and separately a folder listing held for 30 s, while other
--  controls are published, routed and moved to their doors, each with
--  its receipt.
--  One storage lock for every path, held across the hung rename, made
--  every receipt wait for it, and every move with it.
--
--  Runs against an empty directory given as the only argument.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with GNAT.MD5;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Delivery_Receipts;
with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_FS_Test_Hooks;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_Validator;

procedure Stabbypossum_Storage_Stall_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;
   package Q renames Stabbypossum_Spool_Helpers;
   package Receipts renames Stabbypossum_Delivery_Receipts;
   package Hooks renames Stabbypossum_FS_Test_Hooks;

   use type Ada.Calendar.Time;
   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Durable.Publication_Status;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Generation : constant String := "1788361234567800-000";
   Now_Us : constant Q.V2_Timestamp := Durable.Current_Unix_Microseconds;
   Stall_Seconds : constant Duration := 30.0;
   Controls : constant := 10;
   Stalled_Post : constant String := "https://here.example/stalled";
   Stalled_Lane : constant Q.V2_Lane := Q.V2_Lane_Of_Host ("h1.example");
   Failures : Natural := 0;

   procedure Check (OK : Boolean; Name : String) is
   begin
      if not OK then
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failures := Failures + 1;
      end if;
   end Check;

   function Img (N : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));

   Queue : Durable.Queue_Handle;
   Opened : Durable.Open_Status;

   Session : Stabbypossum_Sanitizer_Session.Session;
   Config : Stabbypossum_Server_Config.Server_Config;

   procedure Publish (N : Positive; Post : String) is
      Data : Value := Create_Object;
      Message : Value := Create_Object;
      ID : Unbounded_String;
      Published : Durable.Publication_Status;
   begin
      Set_Field (Message, "type", "Create");
      Set_Field (Message, "id", Post & "/activity");
      Set_Field (Message, "object", Post);
      Set_Field (Data, "message", Message);
      Set_Field (Data, "p_status", 0);
      Set_Field (Data, "no_retry", False);
      Set_Field (Data, "inbox", "https://h" & Img (N) & ".example/inbox");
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
      Check (Published = Durable.Published, "control" & N'Image & " published");
   end Publish;

   --  Every other state's work: Controls deliveries of Post published,
   --  each writing its receipt, routed and validated into ready, then
   --  claimed there and moved to their doors.  Longest is the longest
   --  single step.
   procedure Move_Controls (Post : String; Moved : out Natural;
                            Longest : out Duration) is
      Claimed : Durable.Business_Claim_Status;
      Completion : Durable.Completion_Status;
      Job : Durable.Claimed_Job;
      Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
      Validated : Stabbypossum_Spool_Validator.Validator_Result;
      T0 : Ada.Calendar.Time;
   begin
      Moved := 0;
      Longest := 0.0;
      for N in 1 .. Controls loop
         T0 := Ada.Calendar.Clock;
         Publish (N, Post);
         Longest := Duration'Max (Longest, Ada.Calendar.Clock - T0);
      end loop;
      for Pass in 1 .. 2 * Controls loop
         T0 := Ada.Calendar.Clock;
         Stabbypossum_Sanitizer_Session.Route_One
           (Session, Config, Now_Us, Cycle);
         Stabbypossum_Sanitizer_Session.Validate_One
           (Session, Config, Now_Us, Cycle, Validated);
         Longest := Duration'Max (Longest, Ada.Calendar.Clock - T0);
      end loop;
      for Pass in 1 .. Controls loop
         declare
            T0 : constant Ada.Calendar.Time := Ada.Calendar.Clock;
         begin
            Durable.Claim_Next (Queue, Q.V2_Ready, Now_Us, Claimed, Job);
            exit when Claimed /= Durable.Job_Ready;
            Durable.Dispatch (Queue, Job, Completion);
            if Completion = Durable.Completion_Succeeded then
               Moved := Moved + 1;
            end if;
            Longest := Duration'Max (Longest, Ada.Calendar.Clock - T0);
         end;
      end loop;
   end Move_Controls;

   function Receipts_Sending (Post : String) return Natural is
      Found : Boolean;
      Counts : constant Receipts.State_Counts :=
        Receipts.Count (Base, "alice", GNAT.MD5.Digest (Post), Found);
   begin
      return Counts (Receipts.Sending);
   end Receipts_Sending;

   --  Another state's work, held by one hung call.
   task type Stalled_Work is
      entry Start (Listing : Boolean);
      entry Finish (Took : out Duration);
   end Stalled_Work;

   task body Stalled_Work is
      Is_Listing : Boolean;
      T0 : Ada.Calendar.Time;
      Spent : Duration;
   begin
      accept Start (Listing : Boolean) do
         Is_Listing := Listing;
      end Start;
      T0 := Ada.Calendar.Clock;
      if Is_Listing then
         --  A lane's thread lists its door, on a queue of its own.
         declare
            Own : Durable.Queue_Handle;
            Own_Opened : Durable.Open_Status;
            Claimed : Durable.Business_Claim_Status;
            Job : Durable.Claimed_Job;
         begin
            Durable.Open_Queue
              (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
               Generation, Now_Us, Own, Own_Opened);
            Durable.Claim_Next
              (Own, Q.V2_Egress_Of (Stalled_Lane), Now_Us, Claimed, Job);
         end;
      else
         --  A receipt changing state: its rename hangs.
         Receipts.Note (Base, "alice", Stalled_Post,
                        "https://stalled.example/inbox", Receipts.Sent);
      end if;
      Spent := Ada.Calendar.Clock - T0;
      accept Finish (Took : out Duration) do
         Took := Spent;
      end Finish;
   exception
      when others =>
         Ada.Text_IO.Put_Line ("FAIL the stalled work raised");
   end Stalled_Work;

   procedure Run_Phase (Listing : Boolean; Name : String) is
      Stuck : Stalled_Work;
      Moved : Natural;
      Longest : Duration;
      Took : Duration;
      Post : constant String := "https://here.example/" & Name;
      T0 : Ada.Calendar.Time;
   begin
      if Listing then
         Hooks.Arm_Stall
           (Hooks.Stall_Listing,
            Q.V2_State_Directory_Name (Q.V2_Egress_Of (Stalled_Lane)),
            Stall_Seconds);
      else
         Hooks.Arm_Stall
           (Hooks.Stall_Rename, GNAT.MD5.Digest (Stalled_Post), Stall_Seconds);
      end if;
      Stuck.Start (Listing);
      delay 1.0;
      T0 := Ada.Calendar.Clock;
      Move_Controls (Post, Moved, Longest);
      Ada.Text_IO.Put_Line
        (Name & ": published and moved" & Moved'Image & " controls in"
         & Duration'Image (Ada.Calendar.Clock - T0) & " s, longest step"
         & Longest'Image & " s, receipts" & Natural'Image (Receipts_Sending (Post))
         & ", while the stalled call waits");
      Check (Moved = Controls, Name & ": every control moved");
      --  A step that waited for the stalled call would take close to its
      --  30 s; a step on a slow, busy build machine took 1.4 s in Drone
      --  (build 470) without waiting for anything.  Ten seconds tells the
      --  two apart on any machine.
      Check (Longest < 10.0, Name & ": no step waited for the stalled call");
      Check (Receipts_Sending (Post) = Controls,
             Name & ": every move wrote its receipt");
      Stuck.Finish (Took);
      Ada.Text_IO.Put_Line (Name & ": the stalled call took" & Took'Image & " s");
      Check (Took >= Stall_Seconds, Name & ": the call was held");
   end Run_Phase;

begin
   if Base = "" then
      Ada.Text_IO.Put_Line ("usage: storage_stall_selftest <empty-dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   Durable.Open_Queue
     (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
      Generation, Now_Us, Queue, Opened);
   Check (Opened = Durable.Queue_Ready, "queue opened");
   Config.Basedir := To_Unbounded_String (Base);
   Stabbypossum_Sanitizer_Session.Open (Session, Base, Generation);

   --  The receipt the stalled rename will move.
   Receipts.Note (Base, "alice", Stalled_Post,
                  "https://stalled.example/inbox", Receipts.Sending);

   Run_Phase (Listing => False, Name => "rename");
   Run_Phase (Listing => True, Name => "listing");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("storage stall self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("storage stall self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Storage_Stall_Selftest;
