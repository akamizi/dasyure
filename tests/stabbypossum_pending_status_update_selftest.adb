with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Local_Delivery_Emission_Helpers;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_Spool_Validator;

procedure Stabbypossum_Pending_Status_Update_Selftest is
   use type Stabbypossum_JSON.Value_Kind;
   package Durable renames Stabbypossum_Durable_Spool.V2;
   package Emission renames Stabbypossum_Local_Delivery_Emission_Helpers;
   package Envelope renames Stabbypossum_Spool_Envelope.V2;

   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   UID : constant String := "alice";
   Actor : constant String := "https://local.example/alice";
   Object_ID : constant String := Actor & "/p/1";
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Text_Field (Object : Stabbypossum_JSON.Value; Name : String) return String is
     (if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (Object, Name)
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Object, Name))
          = Stabbypossum_JSON.String_Value
      then String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Object, Name)))
      else "");
begin
   Check (Base /= "", "base argument");
   if Base = "" then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Ada.Directories.Create_Path (Base);

   declare
      Object : Stabbypossum_JSON.Value := Create_Object;
      Message : Stabbypossum_JSON.Value := Create_Object;
      Prepared : Stabbypossum_JSON.Value;
      Expected_Logical_ID : Ada.Strings.Unbounded.Unbounded_String;
      Queue : Durable.Queue_Handle;
      Open_Result : Durable.Open_Status;
      Claim_Result : Durable.Business_Claim_Status;
      Completion : Durable.Completion_Status;
      Job : Durable.Claimed_Job;
      Seen : Natural := 0;
   begin
      Stabbypossum_JSON.Set_Field (Object, "type", "Note");
      Stabbypossum_JSON.Set_Field (Object, "id", Object_ID);
      Stabbypossum_JSON.Set_Field (Object, "attributedTo", Actor);
      Stabbypossum_JSON.Set_Field (Object, "content", "complete updated body");
      Stabbypossum_JSON.Set_Field (Message, "type", "Update");
      Stabbypossum_JSON.Set_Field (Message, "id", Object_ID & "/Update_1");
      Stabbypossum_JSON.Set_Field (Message, "actor", Actor);
      Stabbypossum_JSON.Set_Field (Message, "object", Object);

      Prepared := Message;
      Stabbypossum_JSON.Set_Field (Prepared, Emission.Pending_Status_Update_Field,
         Emission.Pending_Status_Update_Value);
      Expected_Logical_ID :=
        Ada.Strings.Unbounded.To_Unbounded_String
          (String'
             (GNAT.SHA256.Digest
                ("pending-status-update" & ASCII.NUL & UID & ASCII.NUL
                 & Write (Prepared))));

      Check
        (Stabbypossum_Queue_Publisher.Publish_Pending_Status_Update
           (Base, UID, Message),
         "publish complete pending update");
      Check
        (not Stabbypossum_JSON.Has_Field (Message, Emission.Pending_Status_Update_Field),
         "producer does not mutate caller activity");
      Check
        (Stabbypossum_Queue_Publisher.Publish_Pending_Status_Update
           (Base, UID, Message),
         "idempotent pending update retry");
      Check
        (not Stabbypossum_Queue_Publisher.Publish_Pending_Status_Update
           (Base, UID, Stabbypossum_JSON.Create_Null),
         "reject non-object pending update");

      --  A publication enters by tmp: the folders' threads route and
      --  validate it, as in the server, and it waits in ready.
      declare
         Router : Stabbypossum_Sanitizer_Session.Session;
         Router_Config : Stabbypossum_Server_Config.Server_Config;
         Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
         Validated : Stabbypossum_Spool_Validator.Validator_Result;
      begin
         Router_Config.Basedir := Ada.Strings.Unbounded.To_Unbounded_String (Base);
         Stabbypossum_Sanitizer_Session.Open
           (Router, Base, Stabbypossum_Spool_V2_Runtime.Generation);
         for Pass in 1 .. 3 loop
            Stabbypossum_Sanitizer_Session.Route_One
              (Router, Router_Config, Durable.Current_Unix_Microseconds, Cycle);
            Stabbypossum_Sanitizer_Session.Validate_One
              (Router, Router_Config, Durable.Current_Unix_Microseconds, Cycle,
               Validated);
         end loop;
      end;

      Durable.Open_Queue
        (Base,
         Stabbypossum_Spool_Envelope_Helpers.User_Scope,
         UID,
         Stabbypossum_Spool_V2_Runtime.Generation,
         Durable.Current_Unix_Microseconds,
         Queue,
         Open_Result);
      Check (Open_Result = Durable.Queue_Ready, "open user queue");

      loop
         Durable.Claim_Next
           (Queue, Stabbypossum_Spool_Helpers.V2_Ready,
            Durable.Current_Unix_Microseconds,
            Claim_Result,
            Job);
         exit when Claim_Result = Durable.No_Eligible_Job;
         Check (Claim_Result = Durable.Job_Ready, "claim pending update");
         exit when Claim_Result /= Durable.Job_Ready;

         declare
            Decoded : constant Envelope.Decoded_Envelope :=
              Durable.Envelope (Job);
            Data : constant Stabbypossum_JSON.Value := Envelope.Data (Decoded);
            Stored : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Data, "message");
            Stored_Object : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Stored, "object");
         begin
            Seen := Seen + 1;
            Check
              (Envelope.Kind (Decoded) =
                 Stabbypossum_Spool_Envelope_Helpers.Message_Job,
               "pending update remains a Message job");
            Check
              (Envelope.Source (Decoded) =
                 Stabbypossum_Spool_Envelope_Helpers.Internal_Source,
               "pending update has trusted internal source");
            Check
              (Envelope.Logical_ID (Decoded) =
                 Ada.Strings.Unbounded.To_String (Expected_Logical_ID),
               "pending update has stable content identity");
            Check
              (Text_Field (Stored, Emission.Pending_Status_Update_Field) =
                 Emission.Pending_Status_Update_Value,
               "typed pending marker persisted");
            Check
              (Text_Field (Stored, "type") = "Update"
               and then Text_Field (Stored, "actor") = Actor,
               "complete activity persisted");
            Check
              (Text_Field (Stored_Object, "id") = Object_ID
               and then Text_Field (Stored_Object, "content") =
                 "complete updated body",
               "complete canonical object persisted");
         end;

         Durable.Finish (Queue, Job, Completion);
         Check
           (Completion = Durable.Completion_Succeeded,
            "finish pending update");
      end loop;
      Check (Seen = 1, "duplicate publication resolves to one live job");
   end;

   if Failures /= 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Pending_Status_Update_Selftest;
