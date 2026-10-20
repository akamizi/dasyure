with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Sanitization_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;

procedure Stabbypossum_Spool_V2_Envelope_Boundary_Selftest is
   package E renames Stabbypossum_Spool_Envelope_Helpers;
   package Q renames Stabbypossum_Spool_Helpers;
   package S renames Stabbypossum_Sanitization_Helpers;
   package V2 renames Stabbypossum_Spool_Envelope.V2;

   use type V2.Envelope_Status;

   Queue_ID   : constant String := "1788361234567890-02F";
   Created_Us : constant Q.V2_Timestamp := 1_788_361_234_567_890;
   Key_ID     : constant String :=
     "https://peer.example/users/alice#main-key";
   Activity   : constant String :=
     "{""id"":""https://peer.example/activities/1""," &
     """type"":""Create""}";
   Long_Base64 : constant String := String'[1 .. 65_537 => 'A'];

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

   function Request_Object
     (Host : String := "local.example";
      URI  : String := "/inbox";
      Path : String := "/inbox") return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Result, "method", "POST");
      Stabbypossum_JSON.Set_Field (Result, "uri", URI);
      Stabbypossum_JSON.Set_Field (Result, "path", Path);
      Stabbypossum_JSON.Set_Field (Result, "host", Host);
      Stabbypossum_JSON.Set_Field (Result, "date", "Wed, 02 Sep 2026 21:00:00 GMT");
      Stabbypossum_JSON.Set_Field (Result, "digest", "SHA-256=example");
      Stabbypossum_JSON.Set_Field (Result, "content-type", "application/activity+json");
      Stabbypossum_JSON.Set_Field (Result, "accept", "application/activity+json");
      return Result;
   end Request_Object;

   function Message_Data return Stabbypossum_JSON.Value is
      Data    : Stabbypossum_JSON.Value := Create_Object;
      Message : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Message, "id", "https://peer.example/objects/1");
      Stabbypossum_JSON.Set_Field (Message, "type", "Create");
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      return Data;
   end Message_Data;

   procedure Encode_Acquired_Request
     (Request : Stabbypossum_JSON.Value;
      Payload : out Unbounded_String;
      Status  : out V2.Envelope_Status)
   is
   begin
      V2.Encode_Acquired
        (State                 => Q.V2_Ingress,
         Queue_ID              => Queue_ID,
         Logical_ID            => "",
         Scope                 => E.Global_Scope,
         UID                   => "",
         Source                => E.ActivityPub_HTTP_Source,
         Verified_Key_ID       => Key_ID,
         Created_Us            => Created_Us,
         Due_Us                => Created_Us,
         Sanitization_Attempts => 0,
         Last_Result           => S.Result_None,
         Content_Type          => "application/activity+json",
         Raw_Body              => Activity,
         Request               => Request,
         Payload               => Payload,
         Status                => Status);
   end Encode_Acquired_Request;

   procedure Expect_Invalid_Request
     (Request : Stabbypossum_JSON.Value;
      Label   : String)
   is
      Payload : Unbounded_String;
      Status  : V2.Envelope_Status;
   begin
      Encode_Acquired_Request (Request, Payload, Status);
      Check (Status = V2.Invalid_Request, Label);
      Check (Length (Payload) = 0, Label & " leaves no payload");
   end Expect_Invalid_Request;

   procedure Check_Request_Boundary is
      Payload : Unbounded_String;
      Status  : V2.Envelope_Status;
   begin
      Expect_Invalid_Request
        (Request_Object (Host => "!!!"), "invalid host rejected");
      Expect_Invalid_Request
        (Request_Object (Host => "local.example:65536"),
         "invalid host port rejected");
      Expect_Invalid_Request
        (Request_Object
           (Host => "local.example" & ASCII.CR & ASCII.LF & "evil.example"),
         "host CR-LF rejected");
      Expect_Invalid_Request
        (Request_Object (URI => "https://local.example/inbox"),
         "absolute URI is not origin-form");
      Expect_Invalid_Request
        (Request_Object (URI => "inbox", Path => "inbox"),
         "relative URI without slash rejected");
      Expect_Invalid_Request
        (Request_Object (URI => "/inbox", Path => "inbox"),
         "path without origin-form slash rejected");
      Expect_Invalid_Request
        (Request_Object (URI => "/inbox" & ASCII.CR & ASCII.LF & "x"),
         "URI CR-LF rejected");
      Expect_Invalid_Request
        (Request_Object (URI => "/inbox?shared=true", Path => "/other"),
         "URI and path mismatch rejected");
      Expect_Invalid_Request
        (Request_Object
           (URI => "/inbox?shared=true", Path => "/inbox?shared=true"),
         "path query rejected");

      Encode_Acquired_Request
        (Request_Object
           (Host => "local.example:8001",
            URI  => "/inbox?shared=true",
            Path => "/inbox"),
         Payload, Status);
      Check (Status = V2.Envelope_OK, "valid query and host port accepted");
      Check (Length (Payload) > 0, "valid query produces a payload");
   end Check_Request_Boundary;

   procedure Check_Deep_Clones is
      Payload          : Unbounded_String;
      Decoded          : V2.Decoded_Envelope;
      Status           : V2.Envelope_Status;
      Request_Copy     : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Fresh_Request    : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Data_Copy        : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Fresh_Data       : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Message_Copy     : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Fresh_Message    : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
   begin
      Encode_Acquired_Request (Request_Object, Payload, Status);
      Check (Status = V2.Envelope_OK, "request clone fixture encodes");
      if Status = V2.Envelope_OK then
         V2.Decode
           (To_String (Payload), Q.V2_Ingress, Queue_ID, Decoded, Status);
         Check (Status = V2.Envelope_OK, "request clone fixture decodes");
         if Status = V2.Envelope_OK then
            Request_Copy := V2.Request (Decoded);
            Stabbypossum_JSON.Set_Field (Request_Copy, "host", "mutated.example");
            Fresh_Request := V2.Request (Decoded);
            Check
              (Strict_String_Field (Fresh_Request, "host") = "local.example",
               "Request accessor returns a deep clone");
         end if;
      end if;

      V2.Encode_Canonical
        (State                 => Q.V2_Ready,
         Queue_ID              => Queue_ID,
         Logical_ID            => "",
         Scope                 => E.User_Scope,
         Kind                  => E.Message_Job,
         UID                   => "alice",
         Source                => E.Internal_Source,
         Verified_Key_ID       => "",
         Created_Us            => Created_Us,
         Due_Us                => Created_Us,
         Retry_Count           => 0,
         Sanitization_Attempts => 0,
         Last_Result           => S.Result_None,
         Data                  => Message_Data,
         Payload               => Payload,
         Status                => Status);
      Check (Status = V2.Envelope_OK, "data clone fixture encodes");
      if Status = V2.Envelope_OK then
         V2.Decode
           (To_String (Payload), Q.V2_Ready, Queue_ID, Decoded, Status);
         Check (Status = V2.Envelope_OK, "data clone fixture decodes");
         if Status = V2.Envelope_OK then
            Data_Copy := V2.Data (Decoded);
            Stabbypossum_JSON.Set_Field (Data_Copy, "poison", Create (True));
            Message_Copy := Stabbypossum_JSON.Get (Data_Copy, "message");
            Stabbypossum_JSON.Set_Field (Message_Copy, "type", "Delete");
            Stabbypossum_JSON.Set_Field (Data_Copy, "message", Message_Copy);
            Check
              (Strict_String_Field
                 (Stabbypossum_JSON.Get (Data_Copy, "message"), "type") = "Delete",
               "modified child is reinserted into the independent snapshot");
            Fresh_Data := V2.Data (Decoded);
            Fresh_Message := Stabbypossum_JSON.Get (Fresh_Data, "message");
            Check
              (not Stabbypossum_JSON.Has_Field (Fresh_Data, "poison"),
               "Data accessor root does not alias the envelope");
            Check
              (Strict_String_Field (Fresh_Message, "type") = "Create",
               "Data accessor recursively clones nested objects");
         end if;
      end if;
   end Check_Deep_Clones;

   procedure Check_Legacy_Attempts is
      type Attempt_List is array (Positive range <>) of Natural;
      Accepted : constant Attempt_List := Attempt_List'[0, 1, 3];
      Payload  : Unbounded_String;
      Decoded  : V2.Decoded_Envelope;
      Status   : V2.Envelope_Status;
   begin
      for Attempt of Accepted loop
         V2.Encode_Canonical
           (State                 => Q.V2_Ready,
            Queue_ID              => Queue_ID,
            Logical_ID            => "",
            Scope                 => E.User_Scope,
            Kind                  => E.Message_Job,
            UID                   => "alice",
            Source                => E.Legacy_Import_Source,
            Verified_Key_ID       => "",
            Created_Us            => Created_Us,
            Due_Us                => Created_Us,
            Retry_Count           => 0,
            Sanitization_Attempts => Attempt,
            Last_Result           => S.Result_None,
            Data                  => Message_Data,
            Payload               => Payload,
            Status                => Status);
         Check
           (Status = V2.Envelope_OK,
            "legacy attempt accepted" & Natural'Image (Attempt));
         if Status = V2.Envelope_OK then
            V2.Decode
              (To_String (Payload), Q.V2_Ready, Queue_ID, Decoded, Status);
            Check
              (Status = V2.Envelope_OK,
               "legacy attempt decodes" & Natural'Image (Attempt));
            if Status = V2.Envelope_OK then
               Check
                 (V2.Sanitization_Attempts (Decoded) = Attempt,
                  "legacy attempt retained" & Natural'Image (Attempt));
            end if;
         end if;
      end loop;

      V2.Encode_Canonical
        (State                 => Q.V2_Ready,
         Queue_ID              => Queue_ID,
         Logical_ID            => "",
         Scope                 => E.User_Scope,
         Kind                  => E.Message_Job,
         UID                   => "alice",
         Source                => E.Legacy_Import_Source,
         Verified_Key_ID       => "",
         Created_Us            => Created_Us,
         Due_Us                => Created_Us,
         Retry_Count           => 0,
         Sanitization_Attempts => 4,
         Last_Result           => S.Result_None,
         Data                  => Message_Data,
         Payload               => Payload,
         Status                => Status);
      Check
        (Status = V2.Invalid_Sanitization_Metadata,
         "legacy attempt 4 rejected with exact status");
      Check (Length (Payload) = 0, "rejected legacy attempt has no payload");
   end Check_Legacy_Attempts;

   procedure Check_Raw_And_Lexical_Boundaries is
      Payload  : Unbounded_String;
      Decoded  : V2.Decoded_Envelope;
      Status   : V2.Envelope_Status;
      Root     : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Raw      : Stabbypossum_JSON.Value := Create_Object;
      Tampered : Unbounded_String;
   begin
      V2.Encode_Acquired
        (State                 => Q.V2_Ingress,
         Queue_ID              => Queue_ID,
         Logical_ID            => "",
         Scope                 => E.Global_Scope,
         UID                   => "",
         Source                => E.ActivityPub_HTTP_Source,
         Verified_Key_ID       => Key_ID,
         Created_Us            => Created_Us,
         Due_Us                => Created_Us,
         Sanitization_Attempts => 0,
         Last_Result           => S.Result_None,
         Content_Type          => "application/activity+json",
         Raw_Body              => "",
         Request               => Request_Object,
         Payload               => Payload,
         Status                => Status);
      Check (Status = V2.Invalid_Activity, "empty raw body is invalid activity");
      Check (Length (Payload) = 0, "empty raw body has no payload");

      V2.Encode_Canonical
        (State                 => Q.V2_Ready,
         Queue_ID              => Queue_ID,
         Logical_ID            => "",
         Scope                 => E.User_Scope,
         Kind                  => E.Message_Job,
         UID                   => "alice",
         Source                => E.Internal_Source,
         Verified_Key_ID       => "",
         Created_Us            => Created_Us,
         Due_Us                => Created_Us,
         Retry_Count           => 0,
         Sanitization_Attempts => 0,
         Last_Result           => S.Result_None,
         Data                  => Message_Data,
         Payload               => Payload,
         Status                => Status);
      Check (Status = V2.Envelope_OK, "canonical raw fixture encodes");
      if Status = V2.Envelope_OK then
         Root := Read (To_String (Payload));
         Stabbypossum_JSON.Set_Field (Raw, "body_base64", Long_Base64);
         Stabbypossum_JSON.Set_Field (Root, "raw", Raw);
         Tampered := To_Unbounded_String (Write (Root));
         V2.Decode
           (To_String (Tampered), Q.V2_Ready, Queue_ID, Decoded, Status);
         Check
           (Status = V2.Invalid_Field_Set,
            "canonical long raw field is rejected semantically");
      end if;
   end Check_Raw_And_Lexical_Boundaries;

   --  A counter delta is a local_delivery job with an empty projection, no
   --  revision and the closed "counter" object; both scopes admit it.
   procedure Check_Counter_Delta is
      function Delta_Data (Timeline : String) return Stabbypossum_JSON.Value is
         Data    : Stabbypossum_JSON.Value := Create_Object;
         Counter : Stabbypossum_JSON.Value := Create_Object;
      begin
         Stabbypossum_JSON.Set_Field (Data, "operation", "upsert");
         Stabbypossum_JSON.Set_Field (Data, "timeline", Timeline);
         Stabbypossum_JSON.Set_Field (Data, "entry_key", "1788361234567890-000");
         Stabbypossum_JSON.Set_Field (Data, "mutation_key", "1788361234567891-000");
         Stabbypossum_JSON.Set_Field (Data, "entry_id", "https://peer.example/objects/1");
         Stabbypossum_JSON.Set_Field (Data, "object_id", "https://peer.example/objects/1");
         Stabbypossum_JSON.Set_Field (Data, "revision", "");
         Stabbypossum_JSON.Set_Field (Data, "projection_kind", "status");
         Stabbypossum_JSON.Set_Field (Data, "projection", Create_Object);
         Stabbypossum_JSON.Set_Field (Counter, "kind", "add-star");
         Stabbypossum_JSON.Set_Field (Counter, "value", "@alice@peer.example");
         Stabbypossum_JSON.Set_Field (Data, "counter", Counter);
         return Data;
      end Delta_Data;

      procedure Expect_OK
        (Timeline : String;
         Scope    : E.Queue_Scope;
         UID      : String;
         Label    : String)
      is
         Payload : Unbounded_String;
         Status  : V2.Envelope_Status;
      begin
         V2.Encode_Canonical
           (State                 => Q.V2_Ready,
            Queue_ID              => Queue_ID,
            Logical_ID            => "",
            Scope                 => Scope,
            Kind                  => E.Local_Delivery_Job,
            UID                   => UID,
            Source                => E.Internal_Source,
            Verified_Key_ID       => "",
            Created_Us            => Created_Us,
            Due_Us                => Created_Us,
            Retry_Count           => 0,
            Sanitization_Attempts => 0,
            Last_Result           => S.Result_None,
            Data                  => Delta_Data (Timeline),
            Payload               => Payload,
            Status                => Status);
         Check (Status = V2.Envelope_OK,
                Label & " status=" & V2.Envelope_Status'Image (Status));
      end Expect_OK;
   begin
      Expect_OK ("federated", E.Global_Scope, "", "federated counter delta accepted");
      Expect_OK ("home", E.User_Scope, "alice", "home counter delta accepted");
   end Check_Counter_Delta;

begin
   Check_Request_Boundary;
   Check_Counter_Delta;
   Check_Deep_Clones;
   Check_Legacy_Attempts;
   Check_Raw_And_Lexical_Boundaries;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("spool v2 envelope boundary self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("spool v2 envelope boundary self-test failed:" &
         Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Spool_V2_Envelope_Boundary_Selftest;
