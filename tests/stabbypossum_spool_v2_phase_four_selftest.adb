with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Sanitization_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_IO.V2;
with Stabbypossum_Spool_Sanitizer;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Validator;

procedure Stabbypossum_Spool_V2_Phase_Four_Selftest is
   package Envelope renames Stabbypossum_Spool_Envelope.V2;
   package IO renames Stabbypossum_Spool_IO.V2;
   package H renames Stabbypossum_Spool_Helpers;

   use type Envelope.Envelope_Status;
   use type IO.Claim_Status;
   use type IO.Open_Status;
   use type IO.Publish_Status;
   use type IO.Transition_Status;
   use type Stabbypossum_Sanitizer_Session.Cycle_Status;
   use type Stabbypossum_Sanitization_Helpers.Last_Result;
   use type Stabbypossum_Spool_Helpers.V2_Spool_State;
   use type Stabbypossum_Spool_Sanitizer.Sanitizer_Result;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Generation : constant String := "1788361234567800-000";
   Now_Us : constant IO.V2_Timestamp := 1_788_361_234_567_900;
   Key_ID : constant String :=
     "https://peer.example/users/alice#main-key";
   Partition : IO.Partition_Handle;
   Open_Result : IO.Open_Status;
   Publish_Result : IO.Publish_Status;
   Claim_Result : IO.Claim_Status;
   Job : IO.Physical_Job;
   Sanitizer_Session : Stabbypossum_Sanitizer_Session.Session;

   function Request return Stabbypossum_JSON.Value is
      Value : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Value, "method", "POST");
      Stabbypossum_JSON.Set_Field (Value, "uri", "/inbox");
      Stabbypossum_JSON.Set_Field (Value, "path", "/inbox");
      Stabbypossum_JSON.Set_Field (Value, "host", "local.example");
      Stabbypossum_JSON.Set_Field (Value, "date", "Mon, 07 Sep 2026 06:30:00 GMT");
      Stabbypossum_JSON.Set_Field (Value, "digest", "SHA-256=verified");
      Stabbypossum_JSON.Set_Field (Value, "content-type", "application/activity+json");
      Stabbypossum_JSON.Set_Field (Value, "accept", "application/activity+json");
      return Value;
   end Request;

   procedure Publish_Acquired
     (Queue_ID : String;
      Raw_Body : String;
      Attempts : Natural := 0)
   is
      Payload : Unbounded_String;
      Status : Envelope.Envelope_Status;
   begin
      Envelope.Encode_Acquired
        (State                 => Stabbypossum_Spool_Helpers.V2_Ingress,
         Queue_ID              => Queue_ID,
         Logical_ID            => "",
         Scope                 =>
           Stabbypossum_Spool_Envelope_Helpers.Global_Scope,
         UID                   => "",
         Source                =>
           Stabbypossum_Spool_Envelope_Helpers.ActivityPub_HTTP_Source,
         Verified_Key_ID       => Key_ID,
         Created_Us            =>
           Stabbypossum_Spool_Helpers.Parse_V2_Queue_ID
             (Queue_ID).Timestamp_Us,
         Due_Us                => Now_Us,
         Sanitization_Attempts => Attempts,
         Last_Result           =>
           Stabbypossum_Sanitization_Helpers.Result_None,
         Content_Type          => "application/activity+json",
         Raw_Body              => Raw_Body,
         Request               => Request,
         Payload               => Payload,
         Status                => Status);
      pragma Assert (Status = Envelope.Envelope_OK);
      IO.Publish_Control
        (Partition, Queue_ID, Now_Us,
         Stabbypossum_Spool_Helpers.V2_Ingress,
         Stabbypossum_Spool_Helpers.V2_Publish_Untrusted,
         To_String (Payload), Publish_Result);
      pragma Assert (Publish_Result = IO.Control_Published);
      --  Publication ends in tmp; the tmp folder's thread routes it on, as
      --  in the server.
      declare
         Router_Config : Stabbypossum_Server_Config.Server_Config;
         Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
      begin
         Router_Config.Basedir := To_Unbounded_String (Base);
         Stabbypossum_Sanitizer_Session.Route_One
           (Sanitizer_Session, Router_Config, Now_Us, Cycle);
      end;
   end Publish_Acquired;

   --  A sanitized control waits in validation; the validation folder's
   --  thread moves it to ready, as in the server.
   procedure Validate_Pending is
      Router_Config : Stabbypossum_Server_Config.Server_Config;
      Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
      Validated : Stabbypossum_Spool_Validator.Validator_Result;
   begin
      Router_Config.Basedir := To_Unbounded_String (Base);
      for Pass in 1 .. 2 loop
         Stabbypossum_Sanitizer_Session.Validate_One
           (Sanitizer_Session, Router_Config, Now_Us, Cycle, Validated);
      end loop;
   end Validate_Pending;

   function Array_Of
     (Item  : String;
      Count : Natural) return String
   is
      Result : Unbounded_String := To_Unbounded_String ("[");
   begin
      for Index in 1 .. Count loop
         if Index > 1 then
            Append (Result, ',');
         end if;
         Append (Result, Item);
      end loop;
      Append (Result, ']');
      return To_String (Result);
   end Array_Of;

   function Collection_Activity
     (Final_Audience_Count : Natural;
      Tag_Count            : Natural;
      Attachment_Count     : Natural) return String
   is
      Recipient : constant String := """https://peer.example/r""";
      Tag : constant String :=
        "{""type"":""Hashtag"",""name"":""#bounded""}";
      Attachment : constant String :=
        "{""type"":""Document"",""url"":""https://peer.example/a""}";
   begin
      return
        "{""id"":""https://peer.example/a/cardinality"","
        & """type"":""Create"","
        & """actor"":""https://peer.example/users/alice"","
        & """to"":" & Array_Of (Recipient, 410) & ','
        & """cc"":" & Array_Of (Recipient, 410) & ','
        & """object"":{""type"":""Note"","
        & """bto"":" & Array_Of (Recipient, 410) & ','
        & """bcc"":" & Array_Of (Recipient, 409) & ','
        & """audience"":" & Array_Of (Recipient, Final_Audience_Count) & ','
        & """tag"":" & Array_Of (Tag, Tag_Count) & ','
        & """attachment"":" & Array_Of (Attachment, Attachment_Count)
        & "}}";
   end Collection_Activity;

   procedure Sanitize_Case
     (Queue_ID        : String;
      Raw_Body        : String;
      Expected_Result : Stabbypossum_Spool_Sanitizer.Sanitizer_Result;
      Expected_Reason : Stabbypossum_Sanitization_Helpers.Last_Result)
   is
      Result : Stabbypossum_Spool_Sanitizer.Sanitizer_Result;
   begin
      Publish_Acquired (Queue_ID, Raw_Body);
      IO.Claim (Partition, H.V2_Ingress, 0,
                Claim_Result, Job);
      pragma Assert (Claim_Result = IO.Control_Claimed);
      Stabbypossum_Spool_Sanitizer.Sanitize
        (Partition, Job, Now_Us, Result);
      if Result /= Expected_Result then
         Ada.Text_IO.Put_Line
           ("FAIL sanitize " & Queue_ID & ": got " & Result'Image
            & ", expected " & Expected_Result'Image);
      end if;
      pragma Assert (Result = Expected_Result);

      if Result = Stabbypossum_Spool_Sanitizer.Canonical_Ready then
         --  The cleaned control is what the step moved: it waits in
         --  validation, the original payload preserved in it.
         declare
            Canonical : Envelope.Decoded_Envelope;
            Status : Envelope.Envelope_Status;
            Original : constant Stabbypossum_JSON.Value := Read (Raw_Body);
         begin
            pragma Assert
              (IO.State (Job) = Stabbypossum_Spool_Helpers.V2_Validation);
            Envelope.Decode
              (IO.Payload (Job), IO.State (Job), Queue_ID, Canonical, Status);
            pragma Assert (Status = Envelope.Envelope_OK);
            pragma Assert
              (String'
                 (Write
                    (Stabbypossum_JSON.Get (Envelope.Data (Canonical), "message")))
               = String'(Write (Original)));
         end;
      else
         declare
            Quarantined : Envelope.Decoded_Envelope;
            Status : Envelope.Envelope_Status;
         begin
            --  Still raw, it goes on to validation with its reason, and
            --  validation is what stops it.
            pragma Assert
              (IO.State (Job) = Stabbypossum_Spool_Helpers.V2_Validation);
            Envelope.Decode
              (IO.Payload (Job), Stabbypossum_Spool_Helpers.V2_Validation,
               Queue_ID, Quarantined, Status);
            pragma Assert (Status = Envelope.Envelope_OK);
            pragma Assert
              (Envelope.Last_Result (Quarantined) = Expected_Reason);
         end;
      end if;
   end Sanitize_Case;
begin
   pragma Assert (Base /= "");
   IO.Open_Partition (Base, "p-g", Generation, Partition, Open_Result);
   pragma Assert (Open_Result = IO.Partition_Opened);
   pragma Assert (IO.Is_Open (Partition));
   Stabbypossum_Sanitizer_Session.Open (Sanitizer_Session, Base, Generation);

   Publish_Acquired
     ("1788361234567890-02F",
      "{""id"":""https://peer.example/a/1"",""type"":""Create"","
      & """actor"":""https://peer.example/users/alice"",""object"":{}}");
   IO.Claim (Partition, H.V2_Ingress, 0,
                Claim_Result, Job);
   pragma Assert (Claim_Result = IO.Control_Claimed);
   declare
      Result : Stabbypossum_Spool_Sanitizer.Sanitizer_Result;
   begin
      Stabbypossum_Spool_Sanitizer.Sanitize
        (Partition, Job, Now_Us, Result);
      pragma Assert (Result = Stabbypossum_Spool_Sanitizer.Canonical_Ready);
   end;
   Validate_Pending;
   IO.Claim (Partition, H.V2_Ready, Now_Us,
                Claim_Result, Job);
   pragma Assert (Claim_Result = IO.Control_Claimed);
   declare
      Transition : IO.Transition_Status;
   begin
      --  Work done ends in terminal, as Finish does it.
      IO.Move_Claimed
        (Partition, Job, H.V2_Next_State (H.V2_Work_Permanent),
         H.V2_Work_Permanent, 0, Transition);
      pragma Assert (Transition = IO.Transition_Succeeded);
   end;

   --  The session owns its recovered handles and makes bounded progress in
   --  round-robin order without exposing a physical path to the task.
   Publish_Acquired
     ("1788361234567893-032",
      "{""type"":""Create"",""actor"":""https://peer.example/users/alice"",""object"":{}}");
   declare
      Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
      Result : Stabbypossum_Spool_Sanitizer.Sanitizer_Result;
   begin
      Stabbypossum_Sanitizer_Session.Process_One
        (Sanitizer_Session, Now_Us, Cycle, Result);
      pragma Assert (Cycle = Stabbypossum_Sanitizer_Session.Sanitizer_Processed);
      pragma Assert (Result = Stabbypossum_Spool_Sanitizer.Canonical_Ready);
   end;

   --  A structurally valid JSON object that is not an Activity is accepted
   --  only into the acquired stage and is deterministically quarantined.
   Publish_Acquired ("1788361234567891-030", "{}");
   IO.Claim (Partition, H.V2_Ingress, 0,
                Claim_Result, Job);
   pragma Assert (Claim_Result = IO.Control_Claimed);
   declare
      Result : Stabbypossum_Spool_Sanitizer.Sanitizer_Result;
   begin
      Stabbypossum_Spool_Sanitizer.Sanitize
        (Partition, Job, Now_Us, Result);
      pragma Assert
        (Result = Stabbypossum_Spool_Sanitizer.Invalid_Quarantined);
   end;

   --  Field-specific cardinality is cumulative across the Activity and its
   --  nested object. At the exact schema boundaries the original parsed
   --  payload is preserved in the canonical envelope.
   Sanitize_Case
     ("1788361234567900-040",
      Collection_Activity
        (Final_Audience_Count => 409,
         Tag_Count            =>
           Stabbypossum_Sanitization_Helpers.Max_Tag_Entries,
         Attachment_Count     =>
           Stabbypossum_Sanitization_Helpers.Max_Attachment_Entries),
      Stabbypossum_Spool_Sanitizer.Canonical_Ready,
      Stabbypossum_Sanitization_Helpers.Result_None);

   --  410 + 410 + 410 + 409 + 410 = 2_049 combined recipients.
   Sanitize_Case
     ("1788361234567901-041",
      Collection_Activity
        (Final_Audience_Count => 410,
         Tag_Count            => 0,
         Attachment_Count     => 0),
      Stabbypossum_Spool_Sanitizer.Invalid_Quarantined,
      Stabbypossum_Sanitization_Helpers.JSON_Array_Exceeded);

   Sanitize_Case
     ("1788361234567902-042",
      Collection_Activity
        (Final_Audience_Count => 409,
         Tag_Count            =>
           Stabbypossum_Sanitization_Helpers.Max_Tag_Entries + 1,
         Attachment_Count     => 0),
      Stabbypossum_Spool_Sanitizer.Invalid_Quarantined,
      Stabbypossum_Sanitization_Helpers.JSON_Array_Exceeded);

   Sanitize_Case
     ("1788361234567903-043",
      Collection_Activity
        (Final_Audience_Count => 409,
         Tag_Count            => 0,
         Attachment_Count     =>
           Stabbypossum_Sanitization_Helpers.Max_Attachment_Entries + 1),
      Stabbypossum_Spool_Sanitizer.Invalid_Quarantined,
      Stabbypossum_Sanitization_Helpers.JSON_Array_Exceeded);

   --  Nested arrays cannot bypass a field-specific entry limit.
   declare
      Attachment : constant String :=
        "{""type"":""Document"",""url"":""https://peer.example/a""}";
      Nested_Attachments : constant String :=
        "[" & Array_Of
          (Attachment,
           Stabbypossum_Sanitization_Helpers.Max_Attachment_Entries)
        & "," & Array_Of (Attachment, 1) & "]";
      Raw : constant String :=
        "{""type"":""Create"","
        & """actor"":""https://peer.example/users/alice"","
        & """object"":{""type"":""Note"",""attachment"":"
        & Nested_Attachments & "}}";
   begin
      Sanitize_Case
        ("1788361234567904-044", Raw,
         Stabbypossum_Spool_Sanitizer.Invalid_Quarantined,
         Stabbypossum_Sanitization_Helpers.JSON_Array_Exceeded);
   end;

   --  A claim is no state: the control never left ingress, and a handle
   --  of the next process claims it there.
   Publish_Acquired
     ("1788361234567892-031",
      "{""type"":""Delete"",""actor"":""https://peer.example/users/alice""}");
   IO.Claim (Partition, H.V2_Ingress, 0,
                Claim_Result, Job);
   pragma Assert (Claim_Result = IO.Control_Claimed);
   IO.Open_Partition
     (Base, "p-g", "1788361234567801-000", Partition, Open_Result);
   pragma Assert (Open_Result = IO.Partition_Opened);
   IO.Claim (Partition, H.V2_Ingress, 0,
                Claim_Result, Job);
   pragma Assert (Claim_Result = IO.Control_Claimed);

   Ada.Text_IO.Put_Line ("spool v2 phase-four sanitizer self-test ok");
end Stabbypossum_Spool_V2_Phase_Four_Selftest;
