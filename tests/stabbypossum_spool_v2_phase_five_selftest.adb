with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Validator;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;

procedure Stabbypossum_Spool_V2_Phase_Five_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;

   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Durable.Publication_Status;
   use type Stabbypossum_Queue_Publisher.Verified_Input_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Generation : constant String := "1788361234567800-000";
   Now_Us : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
     1_788_361_234_567_900;
   Logical_Digest : constant GNAT.SHA256.Message_Digest :=
     GNAT.SHA256.Digest ("phase-five-canonical");
   Logical_ID : constant String := String (Logical_Digest);
   Queue : Durable.Queue_Handle;
   Open_Result : Durable.Open_Status;
   Publish_Result : Durable.Publication_Status;
   Claim_Result : Durable.Business_Claim_Status;
   Completion_Result : Durable.Completion_Status;
   Physical_ID : Unbounded_String;
   Job : Durable.Claimed_Job;
   Empty : constant Stabbypossum_JSON.Value := Create_Object;
begin
   pragma Assert (Base /= "");
   pragma Assert (Durable.Current_Unix_Microseconds > 1_000_000_000_000_000);
   Durable.Open_Queue
     (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
      Generation, Now_Us, Queue, Open_Result);
   pragma Assert (Open_Result = Durable.Queue_Ready);
   pragma Assert (Durable.Is_Ready (Queue));

   Durable.Publish_Canonical
     (Queue           => Queue,
      Kind            => Stabbypossum_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job,
      Principal_UID   => "",
      Data            => Empty,
      Logical_ID      => Logical_ID,
      Due_Us          => Now_Us,
      Queue_ID        => Physical_ID,
      Status          => Publish_Result);
   pragma Assert (Publish_Result = Durable.Published);
   pragma Assert
     (Stabbypossum_Spool_Helpers.Valid_V2_Queue_ID
        (To_String (Physical_ID)));

   Durable.Publish_Canonical
     (Queue           => Queue,
      Kind            => Stabbypossum_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job,
      Principal_UID   => "",
      Data            => Empty,
      Logical_ID      => Logical_ID,
      Due_Us          => Now_Us,
      Queue_ID        => Physical_ID,
      Status          => Publish_Result);
   pragma Assert (Publish_Result = Durable.Already_Present);

   --  A control enters by tmp and reaches ready through the workers that
   --  run in the server: route, then validate.
   declare
      Session : Stabbypossum_Sanitizer_Session.Session;
      Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
      Validated : Stabbypossum_Spool_Validator.Validator_Result;
      Config : Stabbypossum_Server_Config.Server_Config;
   begin
      Config.Basedir := To_Unbounded_String (Base);
      Stabbypossum_Sanitizer_Session.Open (Session, Base, Generation);
      for Pass in 1 .. 3 loop
         Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
         Stabbypossum_Sanitizer_Session.Validate_One
           (Session, Config, Now_Us, Cycle, Validated);
      end loop;
   end;

   Durable.Claim_Next (Queue, Stabbypossum_Spool_Helpers.V2_Ready, Now_Us, Claim_Result, Job);
   pragma Assert (Claim_Result = Durable.Job_Ready);
   pragma Assert (Durable.Is_Claimed (Job));
   pragma Assert
     (Stabbypossum_Spool_Envelope.V2.Kind (Durable.Envelope (Job)) =
        Stabbypossum_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job);

   --  Nobody else reads this folder: each folder has one thread, and the
   --  control is that thread's until it moves it.

   --  Internal work finishes into terminal; acknowledging is for the
   --  doors (egress, local).
   Durable.Finish (Queue, Job, Completion_Result);
   pragma Assert (Completion_Result = Durable.Completion_Succeeded);
   pragma Assert (not Durable.Is_Claimed (Job));

   declare
      Session_Base : constant String :=
        Ada.Directories.Compose (Base, "worker-session-local");
      Opened : Durable.Open_Status;
      Local_Queue : Durable.Queue_Handle;
      Local_Job : Durable.Claimed_Job;
      Local_Claim : Durable.Business_Claim_Status;
      Local_Completion : Durable.Completion_Status;
      Projection : Stabbypossum_JSON.Value := Create_Object;
      Revision : String (1 .. 64);
      --  The folders' threads and the workers of one process share its
      --  generation.
      Router : Stabbypossum_Sanitizer_Session.Session;
      Router_Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
      Router_Validated : Stabbypossum_Spool_Validator.Validator_Result;
      Router_Config : Stabbypossum_Server_Config.Server_Config;
   begin
      Ada.Directories.Create_Path (Session_Base);
      Router_Config.Basedir := To_Unbounded_String (Session_Base);
      Stabbypossum_Sanitizer_Session.Open
        (Router, Session_Base, Stabbypossum_Spool_V2_Runtime.Generation);
      Durable.Open_Local_Queue
        (Session_Base, "alice", Stabbypossum_Spool_Helpers.V2_Local_Authored,
         Stabbypossum_Spool_V2_Runtime.Generation,
         Durable.Current_Unix_Microseconds, Local_Queue, Opened);
      pragma Assert (Opened = Durable.Queue_Ready);

      --  The publisher and the worker open the partition each on its own;
      --  what one writes, the other reads on the disk.
      Stabbypossum_JSON.Set_Field (Projection, "id", "https://local.example/alice/p/1");
      Stabbypossum_JSON.Set_Field (Projection, "content", "cached worker visibility");
      Revision := GNAT.SHA256.Digest (Write (Projection));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Local_Delivery
           (Base            => Session_Base,
            UID             => "alice",
            Parent_Job_ID   => "phase-five-parent-1",
            Timeline        =>
              Stabbypossum_Local_Delivery_Helpers.Authored_Timeline,
            Operation       =>
              Stabbypossum_Local_Delivery_Helpers.Upsert_Operation,
            Entry_Key       => "1788361234567890-041",
            Mutation_Key    => "1788361234567890-042",
            Entry_ID        => "https://local.example/alice/p/1",
            Object_ID       => "https://local.example/alice/p/1",
            Revision        => Revision,
            Projection_Type =>
              Stabbypossum_Local_Delivery_Helpers.Status_Projection,
            Projection      => Projection));
      --  A local delivery enters by tmp too: the folders' threads route
      --  and validate it, as in the server.
      for Pass in 1 .. 3 loop
         Stabbypossum_Sanitizer_Session.Route_One
           (Router, Router_Config, Durable.Current_Unix_Microseconds,
            Router_Cycle);
         Stabbypossum_Sanitizer_Session.Validate_One
           (Router, Router_Config, Durable.Current_Unix_Microseconds,
            Router_Cycle, Router_Validated);
      end loop;
      --  Validated, it waits in ready; the worker sends it to its door
      --  and the door's worker takes it from local, as in the server.
      Durable.Claim_Next
        (Local_Queue, Stabbypossum_Spool_Helpers.V2_Ready,
         Durable.Current_Unix_Microseconds,
         Local_Claim,
         Local_Job);
      pragma Assert (Local_Claim = Durable.Job_Ready);
      Durable.Dispatch (Local_Queue, Local_Job, Local_Completion);
      pragma Assert (Local_Completion = Durable.Completion_Succeeded);
      Durable.Claim_Next
        (Local_Queue, Stabbypossum_Spool_Helpers.V2_Local,
         Durable.Current_Unix_Microseconds,
         Local_Claim,
         Local_Job);
      pragma Assert (Local_Claim = Durable.Job_Ready);
      pragma Assert
        (Stabbypossum_Spool_Envelope.V2.Kind (Durable.Envelope (Local_Job)) =
           Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job);
      Durable.Finish (Local_Queue, Local_Job, Local_Completion);
      pragma Assert (Local_Completion = Durable.Completion_Succeeded);

      --  Every reader-facing timeline opens.
      for Timeline in Stabbypossum_Spool_Helpers.V2_Local_Home
                   .. Stabbypossum_Spool_Helpers.V2_Local_Groups
      loop
         Durable.Open_Local_Queue
           (Session_Base, "alice", Timeline,
            Stabbypossum_Spool_V2_Runtime.Generation,
            Durable.Current_Unix_Microseconds, Local_Queue, Opened);
         pragma Assert (Opened = Durable.Queue_Ready);
      end loop;
      Durable.Open_Local_Queue
        (Session_Base, "", Stabbypossum_Spool_Helpers.V2_Local_Federated,
         Stabbypossum_Spool_V2_Runtime.Generation,
         Durable.Current_Unix_Microseconds, Local_Queue, Opened);
      pragma Assert (Opened = Durable.Queue_Ready);
   end;

   --  The live logical-ID guard deliberately ends at acknowledgement.  The
   --  business effect remains responsible for replay idempotency.
   Durable.Publish_Canonical
     (Queue           => Queue,
      Kind            => Stabbypossum_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job,
      Principal_UID   => "",
      Data            => Empty,
      Logical_ID      => Logical_ID,
      Due_Us          => Now_Us,
      Queue_ID        => Physical_ID,
      Status          => Publish_Result);
   pragma Assert (Publish_Result = Durable.Published);

   --  Exercise every public canonical producer through its named entry point.
   --  The compiler prevents a caller from selecting a free-form kind string;
   --  the codec still validates each constructor's exact closed data shape.
   declare
      Publisher_Base : constant String :=
        Ada.Directories.Compose (Base, "typed-publishers");
      Message : Stabbypossum_JSON.Value := Create_Object;
      Webmention : Stabbypossum_JSON.Value := Create_Object;
      Email : Stabbypossum_JSON.Value := Create_Object;
      Request : Stabbypossum_JSON.Value := Create_Object;
      Input_Status : Stabbypossum_Queue_Publisher.Verified_Input_Status;
      Raw_Input : constant String :=
        "{""type"":""Create"",""id"":""https://remote.example/a/1"","
        & """actor"":""https://remote.example/users/alice""}";
      Revision : constant String := String'(GNAT.SHA256.Digest ("revision"));
   begin
      Ada.Directories.Create_Path (Publisher_Base);
      Stabbypossum_JSON.Set_Field (Message, "type", "Create");
      Stabbypossum_JSON.Set_Field (Message, "actor", "https://remote.example/users/alice");
      Stabbypossum_JSON.Set_Field (Webmention, "id", "https://remote.example/post/1");
      Stabbypossum_JSON.Set_Field (Webmention, "content", "mention");
      Stabbypossum_JSON.Set_Field (Email, "from", "sender@example.test");
      Stabbypossum_JSON.Set_Field (Email, "to", "receiver@example.test");
      Stabbypossum_JSON.Set_Field (Email, "body", "notification");
      Stabbypossum_JSON.Set_Field (Request, "method", "POST");
      Stabbypossum_JSON.Set_Field (Request, "uri", "/inbox");
      Stabbypossum_JSON.Set_Field (Request, "path", "/inbox");
      Stabbypossum_JSON.Set_Field (Request, "host", "local.example");
      Stabbypossum_JSON.Set_Field (Request, "date", "Sun, 07 Sep 2026 12:00:00 GMT");
      Stabbypossum_JSON.Set_Field (Request, "digest", "SHA-256=test");
      Stabbypossum_JSON.Set_Field (Request, "content-type", "application/activity+json");
      Stabbypossum_JSON.Set_Field (Request, "accept", "application/activity+json");

      Stabbypossum_Queue_Publisher.Publish_Verified_Input
        (Base            => Publisher_Base,
         UID             => "",
         Raw_Body        => Raw_Input,
         Request         => Request,
         Verified_Key_ID => "https://remote.example/users/alice#main-key",
         Activity_ID     => "https://remote.example/a/1",
         Status          => Input_Status);
      pragma Assert
        (Input_Status = Stabbypossum_Queue_Publisher.Input_Published);
      Stabbypossum_Queue_Publisher.Publish_Verified_Input
        (Base            => Publisher_Base,
         UID             => "",
         Raw_Body        => Raw_Input,
         Request         => Request,
         Verified_Key_ID => "https://remote.example/users/alice#main-key",
         Activity_ID     => "https://remote.example/a/1",
         Status          => Input_Status);
      pragma Assert
        (Input_Status = Stabbypossum_Queue_Publisher.Input_Already_Present);

      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Output
           (Publisher_Base, "alice", "https://local.example/alice",
            Message, "https://remote.example/inbox"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_User_Message
           (Publisher_Base, "alice", Message));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Message_Child
           (Publisher_Base, "alice", Logical_ID, Message));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Actor_Refresh
           (Publisher_Base, "alice", "https://remote.example/users/alice"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Object_Request
           (Publisher_Base, "alice", "https://remote.example/post/1"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Object_Request
           (Publisher_Base, "alice", "https://remote.example/post/imported",
            Deliver_Home => True));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Verify_Links
           (Publisher_Base, "alice"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Notify_Webhook
           (Publisher_Base, "alice", Message));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Collect_Outbox
           (Publisher_Base, "alice", "https://remote.example/users/alice"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Collect_Replies
           (Publisher_Base, "alice", "https://remote.example/post/1"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Close_Question
           (Publisher_Base, "alice", "https://local.example/alice/p/1"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Scheduled
           (Publisher_Base, "alice", "https://local.example/alice/p/2",
            "2026-09-07T12:00:00Z"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Webmention
           (Publisher_Base, Webmention));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_RSS_Hashtag_Poll
           (Publisher_Base));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Instance_Policy_Probe
           (Publisher_Base, "remote.example"));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Purge (Publisher_Base));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Fsck (Publisher_Base));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Email (Publisher_Base, Email));
      pragma Assert
        (Stabbypossum_Queue_Publisher.Publish_Ntfy
           (Publisher_Base, "alice", "notification"));
   end;

   Ada.Text_IO.Put_Line ("spool v2 phase-five facade self-test ok");
end Stabbypossum_Spool_V2_Phase_Five_Selftest;
