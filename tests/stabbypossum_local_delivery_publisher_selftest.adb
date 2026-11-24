with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Directories;
with Ada.Text_IO;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Local_Delivery;
with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_Spool_Validator;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;

procedure Stabbypossum_Local_Delivery_Publisher_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;
   package Envelope renames Stabbypossum_Spool_Envelope.V2;

   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;
begin
   if Ada.Command_Line.Argument_Count /= 1 then
      Ada.Text_IO.Put_Line
        ("usage: stabbypossum_local_delivery_publisher_selftest <temp-root>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   declare
      Root : constant String := Ada.Command_Line.Argument (1);
      Projection : Stabbypossum_JSON.Value := Create_Object;
      Revision : String (1 .. 64);
      Queue : Durable.Queue_Handle;
      Job : Durable.Claimed_Job;
      Claim : Durable.Business_Claim_Status;
      Open_Result : Durable.Open_Status;
      Completion : Durable.Completion_Status;
      Generation : constant String := Stabbypossum_Spool_V2_Runtime.Generation;
      Router : Stabbypossum_Sanitizer_Session.Session;
      Router_Config : Stabbypossum_Server_Config.Server_Config;
      Router_Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
      Router_Validated : Stabbypossum_Spool_Validator.Validator_Result;
   begin
      Durable.Open_Local_Queue
        (Base       => Root,
         UID        => "",
         Timeline   => Stabbypossum_Spool_Helpers.V2_Local_Authored,
         Generation => Generation,
         Now_Us     => Durable.Current_Unix_Microseconds,
         Queue      => Queue,
         Status     => Open_Result);
      Check (Open_Result = Durable.Invalid_Queue, "reject ownerless authored");

      Stabbypossum_JSON.Set_Field (Projection, "id", "https://local.example/alice/p/1");
      Stabbypossum_JSON.Set_Field (Projection, "content", "hello");
      Revision := GNAT.SHA256.Digest (Write (Projection));

      for Attempt in 1 .. 2 loop
         Check
           (Stabbypossum_Queue_Publisher.Publish_Local_Delivery
              (Base            => Root,
               UID             => "alice",
               Parent_Job_ID   => "0123456789abcdef0123456789abcdef",
               Timeline        =>
                 Stabbypossum_Local_Delivery_Helpers.Authored_Timeline,
               Operation       =>
                 Stabbypossum_Local_Delivery_Helpers.Upsert_Operation,
               Entry_Key       => "1788361234567890-02F",
               Mutation_Key    => "1788361234567890-030",
               Entry_ID        => "https://local.example/alice/p/1",
               Object_ID       => "https://local.example/alice/p/1",
               Revision        => Revision,
               Projection_Type =>
                 Stabbypossum_Local_Delivery_Helpers.Status_Projection,
               Projection      => Projection),
            "idempotent publish" & Positive'Image (Attempt));
      end loop;

      --  A local delivery enters by tmp: the folders' threads route and
      --  validate it, as in the server, and it waits in ready.
      Router_Config.Basedir := To_Unbounded_String (Root);
      Stabbypossum_Sanitizer_Session.Open (Router, Root, Generation);
      for Pass in 1 .. 3 loop
         Stabbypossum_Sanitizer_Session.Route_One
           (Router, Router_Config, Durable.Current_Unix_Microseconds,
            Router_Cycle);
         Stabbypossum_Sanitizer_Session.Validate_One
           (Router, Router_Config, Durable.Current_Unix_Microseconds,
            Router_Cycle, Router_Validated);
      end loop;

      Durable.Open_Local_Queue
        (Base       => Root,
         UID        => "alice",
         Timeline   => Stabbypossum_Spool_Helpers.V2_Local_Authored,
         Generation => Generation,
         Now_Us     => Durable.Current_Unix_Microseconds,
         Queue      => Queue,
         Status     => Open_Result);
      Check (Open_Result = Durable.Queue_Ready, "open authored partition");
      Durable.Claim_Next
        (Queue, Stabbypossum_Spool_Helpers.V2_Ready, Durable.Current_Unix_Microseconds, Claim, Job);
      Check (Claim = Durable.Job_Ready, "claim child");
      if Claim = Durable.Job_Ready then
         declare
            Value : constant Envelope.Decoded_Envelope :=
              Durable.Envelope (Job);
            Item : constant Stabbypossum_JSON.Value :=
              Envelope.Data (Value);
         begin
            Check
              (Envelope.Kind (Value) =
                 Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job,
               "child kind");
            Check
              (Envelope.Scope (Value) =
                 Stabbypossum_Spool_Envelope_Helpers.User_Scope,
               "child scope");
            Check (Envelope.UID (Value) = "alice", "child uid");
            Check
              (Envelope.Source (Value) =
                 Stabbypossum_Spool_Envelope_Helpers.Internal_Source,
               "child source");
            Check
              (String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Item, "timeline"))) = "authored",
               "child timeline");
            Check
              (String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Item, "entry_key"))) =
                 "1788361234567890-02F",
               "child entry key");
            --  From ready it goes to its door, and the door's worker
            --  finishes it.
            Durable.Dispatch (Queue, Job, Completion);
            Check
              (Completion = Durable.Completion_Succeeded,
               "dispatch child to local");
            Durable.Claim_Next
              (Queue, Stabbypossum_Spool_Helpers.V2_Local,
               Durable.Current_Unix_Microseconds, Claim, Job);
            Check (Claim = Durable.Job_Ready, "claim child from local");
            if Claim = Durable.Job_Ready then
               Durable.Finish (Queue, Job, Completion);
               Check
                 (Completion = Durable.Completion_Succeeded,
                  "finish child");
            end if;
         end;
      end if;
   end;

   --  The federated timeline becomes the Home of the system user
   --  federated: moved whole, and merged when a rollback wrote the old
   --  folder again (doc/federated-user.md).
   declare
      use Ada.Directories;
      Base : constant String :=
        Compose (Compose (Current_Directory, "obj"), "federated-move-selftest");
      Old  : constant String := Compose (Compose (Base, "maildir-v1"), "federated");
      Home : constant String :=
        Compose (Compose (Compose (Compose (Base, "user"), "federated"),
                          "maildir-v1"), "home");
      Config : Stabbypossum_Server_Config.Server_Config;

      procedure Put (Folder, Name, Text : String) is
         F : Ada.Text_IO.File_Type;
      begin
         Create_Path (Folder);
         Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, Compose (Folder, Name));
         Ada.Text_IO.Put (F, Text);
         Ada.Text_IO.Close (F);
      end Put;

      Copy  : constant String := "1795000000000001-000_x_a_a_status_1795000000000001-000_i.json";
      Later : constant String := "1795000000000002-000_x_b_b_status_1795000000000002-000_i.json";
   begin
      if Exists (Base) then
         Delete_Tree (Base);
      end if;
      Config.Basedir := To_Unbounded_String (Base);
      Check (Stabbypossum_Local_Delivery.Move_Federated_Home (Config),
             "nothing to move is fine");
      Put (Compose (Compose (Old, "new"), "0001"), Copy, "{}");
      Check (Stabbypossum_Local_Delivery.Move_Federated_Home (Config)
               and then not Exists (Old)
               and then Exists (Compose (Compose (Compose (Home, "new"), "0001"), Copy)),
             "the federated timeline moves whole into the federated user's Home");
      Put (Compose (Compose (Old, "new"), "0001"), Copy, "{}");
      Put (Compose (Compose (Old, "cur"), "0001"), Later, "{}");
      Check (Stabbypossum_Local_Delivery.Move_Federated_Home (Config)
               and then not Exists (Old)
               and then Exists (Compose (Compose (Compose (Home, "new"), "0001"), Copy))
               and then Exists (Compose (Compose (Compose (Home, "cur"), "0001"), Later)),
             "an old folder written again is merged into Home, a copy kept once");
   end;

   if Failures /= 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("local delivery publisher selftest: OK");
   end if;
end Stabbypossum_Local_Delivery_Publisher_Selftest;
