with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada.Strings.Fixed;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_FS;
with Stabbypossum_FS_Test_Hooks;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Sanitization_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_Spool_Validator;

procedure Stabbypossum_Queue_Publisher_Recovery_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;

   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Durable.Publication_Status;
   use type Stabbypossum_Sanitization_Helpers.Last_Result;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Now_Us : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
     Durable.Current_Unix_Microseconds;
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Strict_String_Field
     (Object : Stabbypossum_JSON.Value;
      Name   : String) return String
     renames Stabbypossum_JSON.Require_String_Field;

   function Digest (Value : String) return String is
     (String'(GNAT.SHA256.Digest (Value)));

   procedure Finish
     (Queue : in out Durable.Queue_Handle;
      Job   : in out Durable.Claimed_Job;
      Label : String)
   is
      Status : Durable.Completion_Status;
   begin
      Durable.Finish (Queue, Job, Status);
      Check (Status = Durable.Completion_Succeeded, Label & " finish");
   end Finish;

   --  Publications enter by tmp: route and validate them, as the server's
   --  folder threads do, so they wait in ready.
   procedure Route (Base : String) is
      Router : Stabbypossum_Sanitizer_Session.Session;
      Router_Config : Stabbypossum_Server_Config.Server_Config;
      Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
      Validated : Stabbypossum_Spool_Validator.Validator_Result;
   begin
      Router_Config.Basedir := Ada.Strings.Unbounded.To_Unbounded_String (Base);
      Stabbypossum_Sanitizer_Session.Open
        (Router, Base, Stabbypossum_Spool_V2_Runtime.Generation);
      for Pass in 1 .. 4 loop
         Stabbypossum_Sanitizer_Session.Route_One
           (Router, Router_Config, Durable.Current_Unix_Microseconds, Cycle);
         Stabbypossum_Sanitizer_Session.Validate_One
           (Router, Router_Config, Durable.Current_Unix_Microseconds, Cycle,
            Validated);
      end loop;
   end Route;

begin
   Check (Base /= "", "base argument");
   if Base = "" then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Ada.Directories.Create_Path (Base);

   --  Warm the cached global publisher handle, then make the durable rename
   --  report an unconfirmed outcome.  The rename was done, so the disk says
   --  the control entered tmp: the publication happened, and the same
   --  logical publication asked again is Already_Present -- one live job.
   Check
     (Stabbypossum_Queue_Publisher.Publish_Instance_Policy_Probe
        (Base, "warm.example"),
      "warm cached publisher");
   Stabbypossum_FS_Test_Hooks.Arm (Stabbypossum_FS_Test_Hooks.After_Rename);
   Check
     (Stabbypossum_Queue_Publisher.Publish_Instance_Policy_Probe
        (Base, "EXAMPLE.COM.:443"),
      "an unconfirmed publication settled from the disk as done");
   Stabbypossum_FS_Test_Hooks.Reset;
   Check
     (Stabbypossum_Queue_Publisher.Publish_Instance_Policy_Probe
        (Base, "example.com"),
      "the same publication again is already present");
   Route (Base);

   declare
      Queue : Durable.Queue_Handle;
      Open_Result : Durable.Open_Status;
      Claim_Result : Durable.Business_Claim_Status;
      Completion : Durable.Completion_Status;
      Job : Durable.Claimed_Job;
      Target_Count : Natural := 0;
      Expected : constant String :=
        Digest ("instance-probe" & ASCII.NUL & "example.com");
   begin
      Durable.Open_Queue
        (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
         Stabbypossum_Spool_V2_Runtime.Generation, Now_Us,
         Queue, Open_Result);
      Check (Open_Result = Durable.Queue_Ready, "open recovered global queue");
      loop
         Durable.Claim_Next
           (Queue, Stabbypossum_Spool_Helpers.V2_Ready, Durable.Current_Unix_Microseconds, Claim_Result, Job);
         exit when Claim_Result = Durable.No_Eligible_Job;
         Check (Claim_Result = Durable.Job_Ready, "claim probe job");
         exit when Claim_Result /= Durable.Job_Ready;
         declare
            Envelope : constant Stabbypossum_Spool_Envelope.V2.Decoded_Envelope :=
              Durable.Envelope (Job);
            Data : constant Stabbypossum_JSON.Value :=
              Stabbypossum_Spool_Envelope.V2.Data (Envelope);
            Message : Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Data, "message");
         begin
            if Strict_String_Field (Message, "host") = "example.com" then
               Target_Count := Target_Count + 1;
               Check
                 (Stabbypossum_Spool_Envelope.V2.Logical_ID (Envelope) = Expected,
                  "instance probe domain and normalized-host identity");
            end if;
         end;
         Durable.Finish (Queue, Job, Completion);
         Check
           (Completion = Durable.Completion_Succeeded,
            "finish probe job");
      end loop;
      Check (Target_Count = 1,
             "one live publication after the unconfirmed one (found"
             & Target_Count'Image & ")");
   end;

   declare
      User_Base : constant String := Ada.Directories.Compose (Base, "identity");
      Message : Stabbypossum_JSON.Value := Create_Object;
      Request : Stabbypossum_JSON.Value := Create_Object;
      Parent_Logical_ID : constant String := Digest ("parent-logical");
      Expected_Input : constant String :=
        Digest
          ("input-child" & ASCII.NUL & Parent_Logical_ID
           & ASCII.NUL & "alice");
      Expected_Message : constant String :=
        Digest
          ("message-child" & ASCII.NUL & Parent_Logical_ID
           & ASCII.NUL & "alice");
      Queue : Durable.Queue_Handle;
      Open_Result : Durable.Open_Status;
      Claim_Result : Durable.Business_Claim_Status;
      Job : Durable.Claimed_Job;
      Seen_Input : Natural := 0;
      Seen_Message : Natural := 0;
   begin
      Ada.Directories.Create_Path (User_Base);
      Stabbypossum_JSON.Set_Field (Message, "type", "Create");
      Stabbypossum_JSON.Set_Field (Message, "actor", "https://remote.example/alice");
      Stabbypossum_JSON.Set_Field (Request, "method", "POST");
      Stabbypossum_JSON.Set_Field (Request, "uri", "/inbox");
      Stabbypossum_JSON.Set_Field (Request, "path", "/inbox");
      Stabbypossum_JSON.Set_Field (Request, "host", "local.example");
      Stabbypossum_JSON.Set_Field (Request, "date", "Sun, 07 Sep 2026 12:00:00 GMT");
      Stabbypossum_JSON.Set_Field (Request, "digest", "SHA-256=test");
      Stabbypossum_JSON.Set_Field (Request, "content-type", "application/activity+json");
      Stabbypossum_JSON.Set_Field (Request, "accept", "application/activity+json");

      Check
        (Stabbypossum_Queue_Publisher.Publish_Input_Child
           (User_Base, "alice", Parent_Logical_ID, Message, Request,
            "https://remote.example/alice#main-key"),
         "publish input child");
      Check
        (Stabbypossum_Queue_Publisher.Publish_Input_Child
           (User_Base, "alice", Parent_Logical_ID, Message, Request,
            "https://remote.example/alice#main-key"),
         "deduplicate input child");
      Check
        (Stabbypossum_Queue_Publisher.Publish_Message_Child
           (User_Base, "alice", Parent_Logical_ID, Message),
         "publish message child");
      Check
        (Stabbypossum_Queue_Publisher.Publish_Message_Child
           (User_Base, "alice", Parent_Logical_ID, Message),
         "deduplicate message child");
      Route (User_Base);

      Durable.Open_Queue
        (User_Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, "alice",
         Stabbypossum_Spool_V2_Runtime.Generation, Now_Us,
         Queue, Open_Result);
      Check (Open_Result = Durable.Queue_Ready, "open identity user queue");
      loop
         Durable.Claim_Next
           (Queue, Stabbypossum_Spool_Helpers.V2_Ready, Durable.Current_Unix_Microseconds, Claim_Result, Job);
         exit when Claim_Result = Durable.No_Eligible_Job;
         Check (Claim_Result = Durable.Job_Ready, "claim identity job");
         exit when Claim_Result /= Durable.Job_Ready;
         declare
            Envelope : constant Stabbypossum_Spool_Envelope.V2.Decoded_Envelope :=
              Durable.Envelope (Job);
            Logical_ID : constant String :=
              Stabbypossum_Spool_Envelope.V2.Logical_ID (Envelope);
         begin
            if Logical_ID = Expected_Input then
               Seen_Input := Seen_Input + 1;
            elsif Logical_ID = Expected_Message then
               Seen_Message := Seen_Message + 1;
            end if;
         end;
         Finish (Queue, Job, "identity job");
      end loop;
      Check (Seen_Input = 1, "stable parent logical-id input child");
      Check (Seen_Message = 1, "stable parent logical-id message child");
   end;

   --  Terminal moves retain a bounded, machine-readable business result.
   declare
      Terminal_Base : constant String :=
        Ada.Directories.Compose (Base, "terminal-result");
      Queue : Durable.Queue_Handle;
      Open_Result : Durable.Open_Status;
      Publish_Result : Durable.Publication_Status;
      Claim_Result : Durable.Business_Claim_Status;
      Completion : Durable.Completion_Status;
      Job : Durable.Claimed_Job;
      Physical_ID : Ada.Strings.Unbounded.Unbounded_String;
      Empty : constant Stabbypossum_JSON.Value := Create_Object;

      --  What the terminal control on the disk says it ended with: the
      --  disk is the truth, not the job the step was given.
      function Terminal_Result return Stabbypossum_Sanitization_Helpers.Last_Result is
         Result : Stabbypossum_Sanitization_Helpers.Last_Result :=
           Stabbypossum_Sanitization_Helpers.Result_None;
         Name : constant String :=
           Ada.Strings.Unbounded.To_String (Physical_ID) & ".json";

         procedure Walk (Dir : String) is
            use Ada.Directories;
            Search : Search_Type;
            Item   : Directory_Entry_Type;
         begin
            Start_Search (Search, Dir, "");
            while More_Entries (Search) loop
               Get_Next_Entry (Search, Item);
               if Kind (Item) = Directory
                 and then Simple_Name (Item) not in "." | ".."
               then
                  Walk (Full_Name (Item));
               elsif Kind (Item) = Ordinary_File
                 and then Simple_Name (Item) = Name
                 and then Ada.Strings.Fixed.Index (Full_Name (Item), "/terminal/") /= 0
               then
                  declare
                     Decoded : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
                     Status : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
                  begin
                     Stabbypossum_Spool_Envelope.V2.Decode
                       (Stabbypossum_FS.Read_Text_File_Under
                          (Terminal_Base, Full_Name (Item)),
                        Stabbypossum_Spool_Helpers.V2_Terminal,
                        Ada.Strings.Unbounded.To_String (Physical_ID),
                        Decoded, Status);
                     if Stabbypossum_Spool_Envelope.V2."=" (Status,
                          Stabbypossum_Spool_Envelope.V2.Envelope_OK)
                     then
                        Result := Stabbypossum_Spool_Envelope.V2.Last_Result (Decoded);
                     end if;
                  end;
               end if;
            end loop;
            End_Search (Search);
         end Walk;
      begin
         Walk (Terminal_Base);
         return Result;
      end Terminal_Result;

      procedure Publish_And_Claim is
      begin
         Durable.Publish_Canonical
           (Queue         => Queue,
            Kind          => Stabbypossum_Spool_Envelope_Helpers.Purge_Job,
            Principal_UID => "",
            Data          => Empty,
            Logical_ID    => "",
            Due_Us        => Durable.Current_Unix_Microseconds,
            Queue_ID      => Physical_ID,
            Status        => Publish_Result);
         Check (Publish_Result = Durable.Published, "publish terminal job");
         Route (Terminal_Base);
         Durable.Claim_Next
           (Queue, Stabbypossum_Spool_Helpers.V2_Ready, Durable.Current_Unix_Microseconds, Claim_Result, Job);
         Check (Claim_Result = Durable.Job_Ready, "claim terminal job");
      end Publish_And_Claim;
   begin
      Ada.Directories.Create_Path (Terminal_Base);
      Durable.Open_Queue
        (Terminal_Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
         Stabbypossum_Spool_V2_Runtime.Generation, Now_Us,
         Queue, Open_Result);
      Check (Open_Result = Durable.Queue_Ready, "open terminal queue");

      Publish_And_Claim;
      Durable.Fail
        (Queue, Job, Durable.Current_Unix_Microseconds, Completion);
      Check (Completion = Durable.Completion_Succeeded, "terminal fail move");
      Check
        (Terminal_Result =
           Stabbypossum_Sanitization_Helpers.Business_Permanent,
         "failed last_result");

      Publish_And_Claim;
      Durable.Exhaust
        (Queue, Job, Durable.Current_Unix_Microseconds, Completion);
      Check
        (Completion = Durable.Completion_Succeeded, "terminal exhaust move");
      Check
        (Terminal_Result =
           Stabbypossum_Sanitization_Helpers.Business_Exhausted,
         "exhausted last_result");

      Publish_And_Claim;
      Durable.Quarantine
        (Queue, Job, Durable.Current_Unix_Microseconds, Completion);
      Check
        (Completion = Durable.Completion_Succeeded, "terminal quarantine move");
      Check
        (Terminal_Result =
           Stabbypossum_Sanitization_Helpers.Business_Invalid,
         "quarantine last_result");
   end;

   Stabbypossum_FS_Test_Hooks.Reset;
   if Failures = 0 then
      Ada.Text_IO.Put_Line ("queue publisher recovery self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("queue publisher recovery self-test failures:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
exception
   when others =>
      Stabbypossum_FS_Test_Hooks.Reset;
      raise;
end Stabbypossum_Queue_Publisher_Recovery_Selftest;
