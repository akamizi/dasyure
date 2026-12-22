with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;
with Dasyure_JSON; use Dasyure_JSON;

with Dasyure_Sanitization_Helpers;
with Dasyure_Spool_Envelope.V2;
with Dasyure_Spool_Envelope_Helpers;
with Dasyure_Spool_Helpers;

procedure Dasyure_Spool_V2_Envelope_Selftest is
   package E renames Dasyure_Spool_Envelope_Helpers;
   package V2 renames Dasyure_Spool_Envelope.V2;
   package Q renames Dasyure_Spool_Helpers;
   package S renames Dasyure_Sanitization_Helpers;

   use type E.Job_Kind;
   use type E.Queue_Scope;
   use type V2.Envelope_Status;

   Queue_ID   : constant String := "1788361234567890-02F";
   Created_Us : constant Q.V2_Timestamp := 1_788_361_234_567_890;
   Zero_Hash  : constant String (1 .. 64) := (others => '0');
   Key_ID     : constant String :=
     "https://peer.example/users/alice#main-key";
   Failures   : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Replace_Once
     (Source : String;
      From   : String;
      Into   : String) return String
   is
      Position : constant Natural := Ada.Strings.Fixed.Index (Source, From);
   begin
      if Position = 0 then
         return Source;
      end if;
      return Source (Source'First .. Position - 1) & Into
        & Source (Position + From'Length .. Source'Last);
   end Replace_Once;

   function Request_Object return Dasyure_JSON.Value is
      Result : Dasyure_JSON.Value := Create_Object;
   begin
      Dasyure_JSON.Set_Field (Result, "method", "POST");
      Dasyure_JSON.Set_Field (Result, "uri", "/inbox");
      Dasyure_JSON.Set_Field (Result, "path", "/inbox");
      Dasyure_JSON.Set_Field (Result, "host", "local.example");
      Dasyure_JSON.Set_Field (Result, "date", "Wed, 02 Sep 2026 21:00:00 GMT");
      Dasyure_JSON.Set_Field (Result, "digest", "SHA-256=example");
      Dasyure_JSON.Set_Field (Result, "content-type", "application/activity+json");
      Dasyure_JSON.Set_Field (Result, "accept", "application/activity+json");
      return Result;
   end Request_Object;

   function Message_Object return Dasyure_JSON.Value is
      Result : Dasyure_JSON.Value := Create_Object;
   begin
      Dasyure_JSON.Set_Field (Result, "id", "https://peer.example/objects/1");
      Dasyure_JSON.Set_Field (Result, "type", "Create");
      return Result;
   end Message_Object;

   function SHA256_Hex (Value : String) return String is
   begin
      return GNAT.SHA256.Digest (Value);
   end SHA256_Hex;

   function Data_For (Kind : E.Job_Kind) return Dasyure_JSON.Value is
      Data       : Dasyure_JSON.Value := Create_Object;
      Message    : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Projection : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
   begin
      case Kind is
         when E.Input_Job =>
            Dasyure_JSON.Set_Field (Data, "message", Message_Object);
            Dasyure_JSON.Set_Field (Data, "req", Request_Object);
         when E.Output_Job =>
            Dasyure_JSON.Set_Field (Data, "message", Message_Object);
            Dasyure_JSON.Set_Field (Data, "p_status", Integer'(0));
            Dasyure_JSON.Set_Field (Data, "no_retry", False);
            Dasyure_JSON.Set_Field (Data, "inbox", "https://peer.example/inbox");
            Dasyure_JSON.Set_Field (Data, "keyid", "https://local.example/alice");
            Dasyure_JSON.Set_Field (Data, "target_actor", "");
            --  As 1.4.31 and before wrote a copy to a collected inbox:
            --  still a valid control, so one left queued is delivered.
            Dasyure_JSON.Set_Field (Data, "broadcast", True);
         when E.Message_Job | E.Notify_Webhook_Job =>
            Dasyure_JSON.Set_Field (Data, "message", Message_Object);
         when E.Actor_Refresh_Job =>
            Dasyure_JSON.Set_Field (Data, "actor", "https://peer.example/users/alice");
         when E.Object_Request_Job | E.Collect_Outbox_Job
            | E.Collect_Replies_Job | E.Close_Question_Job
            | E.Scheduled_Job =>
            Dasyure_JSON.Set_Field (Data, "message", "https://peer.example/objects/1");
         when E.Verify_Links_Job =>
            Dasyure_JSON.Set_Field (Data, "message", "");
         when E.Webmention_Job =>
            Message := Create_Object;
            Dasyure_JSON.Set_Field (Message, "id", "https://peer.example/articles/1");
            Dasyure_JSON.Set_Field (Message, "content", "hello");
            Dasyure_JSON.Set_Field (Data, "message", Message);
         when E.RSS_Hashtag_Poll_Job | E.Purge_Job | E.Fsck_Job =>
            null;
         when E.Instance_Policy_Probe_Job =>
            Message := Create_Object;
            Dasyure_JSON.Set_Field (Message, "host", "peer.example");
            Dasyure_JSON.Set_Field (Data, "message", Message);
         when E.Email_Job =>
            Message := Create_Object;
            Dasyure_JSON.Set_Field (Message, "from", "alice@local.example");
            Dasyure_JSON.Set_Field (Message, "to", "bob@peer.example");
            Dasyure_JSON.Set_Field (Message, "body", "hello");
            Dasyure_JSON.Set_Field (Data, "message", Message);
         when E.Ntfy_Job =>
            Dasyure_JSON.Set_Field (Data, "message", "hello");
            Dasyure_JSON.Set_Field (Data, "config_ref", "user.json#ntfy");
         when E.Account_Import_Job =>
            Dasyure_JSON.Set_Field (Data, "operation", "block");
            Dasyure_JSON.Set_Field (Data, "account", "alice@peer.example");
            Dasyure_JSON.Set_Field (Data, "batch", "1790558074-0af3");
         when E.Local_Action_Job =>
            Dasyure_JSON.Set_Field (Data, "action", "clear_notifications");
            Dasyure_JSON.Set_Field (Data, "timeline", "notifications");
         when E.Local_Delivery_Job =>
            Projection := Create_Object;
            Dasyure_JSON.Set_Field (Projection, "id", "https://peer.example/objects/local-delivery");
            Dasyure_JSON.Set_Field (Projection, "content", "hello");
            Dasyure_JSON.Set_Field (Data, "operation", "upsert");
            Dasyure_JSON.Set_Field (Data, "timeline", "federated");
            Dasyure_JSON.Set_Field (Data, "entry_key", "1788361234567890-02F");
            Dasyure_JSON.Set_Field (Data, "mutation_key", "1788361234567890-030");
            Dasyure_JSON.Set_Field (Data, "entry_id", "https://peer.example/entries/local-delivery");
            Dasyure_JSON.Set_Field (Data, "object_id", "https://peer.example/objects/local-delivery");
            Dasyure_JSON.Set_Field (Data, "revision",
               SHA256_Hex (Write (Projection)));
            Dasyure_JSON.Set_Field (Data, "projection_kind", "status");
            Dasyure_JSON.Set_Field (Data, "projection", Projection);
         when E.Unknown_Job =>
            Dasyure_JSON.Set_Field (Data, "unexpected", True);
      end case;
      return Data;
   end Data_For;

   function Scope_For (Kind : E.Job_Kind) return E.Queue_Scope is
   begin
      if Kind in E.Message_Job | E.Actor_Refresh_Job | E.Object_Request_Job
        | E.Verify_Links_Job | E.Notify_Webhook_Job | E.Collect_Outbox_Job
        | E.Collect_Replies_Job | E.Close_Question_Job | E.Scheduled_Job
        | E.Account_Import_Job | E.Local_Action_Job
      then
         return E.User_Scope;
      end if;
      return E.Global_Scope;
   end Scope_For;

   function UID_For
     (Kind  : E.Job_Kind;
      Scope : E.Queue_Scope) return String
   is
   begin
      if Scope = E.User_Scope or else Kind in E.Output_Job | E.Ntfy_Job then
         return "alice";
      end if;
      return "";
   end UID_For;

   procedure Check_Canonical_Kind (Kind : E.Job_Kind) is
      Scope    : constant E.Queue_Scope := Scope_For (Kind);
      UID      : constant String := UID_For (Kind, Scope);
      Payload  : Unbounded_String;
      Decoded  : V2.Decoded_Envelope;
      Status   : V2.Envelope_Status;
   begin
      V2.Encode_Canonical
        (State                 => Q.V2_Ready,
         Queue_ID              => Queue_ID,
         Logical_ID            => "",
         Scope                 => Scope,
         Kind                  => Kind,
         UID                   => UID,
         Source                => E.Internal_Source,
         Verified_Key_ID       => "",
         Created_Us            => Created_Us,
         Due_Us                => Created_Us,
         Retry_Count           => 0,
         Sanitization_Attempts => 0,
         Last_Result           => S.Result_None,
         Data                  => Data_For (Kind),
         Payload               => Payload,
         Status                => Status);
      Check (Status = V2.Envelope_OK,
             "canonical encode " & E.Kind_Name (Kind));
      if Status = V2.Envelope_OK then
         V2.Decode
           (To_String (Payload), Q.V2_Ready, Queue_ID, Decoded, Status);
         Check (Status = V2.Envelope_OK and then V2.Is_Valid (Decoded),
                "canonical decode " & E.Kind_Name (Kind));
         Check (V2.Kind (Decoded) = Kind,
                "canonical kind binding " & E.Kind_Name (Kind));
         Check (V2.Scope (Decoded) = Scope,
                "canonical scope binding " & E.Kind_Name (Kind));
         Check (V2.UID (Decoded) = UID,
                "canonical uid binding " & E.Kind_Name (Kind));
      end if;
   end Check_Canonical_Kind;

   procedure Check_Acquired is
      Activity : constant String :=
        "{""id"":""https://peer.example/activities/1"",""type"":""Create""}";
      Payload  : Unbounded_String;
      Decoded  : V2.Decoded_Envelope;
      Status   : V2.Envelope_Status;
      Tampered : Unbounded_String;
   begin
      V2.Encode_Acquired
        (State                 => Q.V2_Ingress,
         Queue_ID              => Queue_ID,
         Logical_ID            => Zero_Hash,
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
         Request               => Request_Object,
         Payload               => Payload,
         Status                => Status);
      Check
        (Status = V2.Envelope_OK,
         "acquired encode status=" & V2.Envelope_Status'Image (Status));
      if Status /= V2.Envelope_OK then
         return;
      end if;

      V2.Decode
        (To_String (Payload), Q.V2_Ingress, Queue_ID, Decoded, Status);
      Check (Status = V2.Envelope_OK and then V2.Is_Valid (Decoded),
             "acquired decode");
      Check (V2.Raw_Body (Decoded) = Activity, "acquired exact body");
      Check (V2.Verified_Key_ID (Decoded) = Key_ID,
             "acquired verified key binding");
      Check (V2.Logical_ID (Decoded) = Zero_Hash,
             "acquired logical id binding");

      V2.Decode
        (To_String (Payload), Q.V2_Ready, Queue_ID, Decoded, Status);
      Check (Status = V2.Invalid_State_Envelope,
             "acquired cannot enter ready");
      V2.Decode
        (To_String (Payload), Q.V2_Ingress,
         "1788361234567890-030", Decoded, Status);
      Check (Status = V2.Invalid_Queue_ID,
             "filename queue id is authoritative");

      Tampered := To_Unbounded_String
        (Replace_Once (To_String (Payload), """schema"":2", """schema"":3"));
      V2.Decode
        (To_String (Tampered), Q.V2_Ingress, Queue_ID, Decoded, Status);
      Check (Status = V2.Invalid_Schema, "schema mismatch rejected");

      Tampered := To_Unbounded_String
        (Replace_Once
           (To_String (Payload), """data"":null}",
            """data"":null,""seckey"":""secret""}"));
      V2.Decode
        (To_String (Tampered), Q.V2_Ingress, Queue_ID, Decoded, Status);
      Check (Status = V2.Invalid_Field_Set,
             "unknown secret top-level field rejected");

      Tampered := To_Unbounded_String
        (Replace_Once
           (To_String (Payload),
            """body_sha256"":""" & SHA256_Hex (Activity) & """",
            """body_sha256"":""" & Zero_Hash & """"));
      V2.Decode
        (To_String (Tampered), Q.V2_Ingress, Queue_ID, Decoded, Status);
      Check (Status = V2.Raw_Hash_Mismatch,
             "tampered raw hash rejected");

      V2.Encode_Acquired
        (Q.V2_Ingress, Queue_ID, "", E.Global_Scope, "",
         E.ActivityPub_HTTP_Source, Key_ID, Created_Us, Created_Us, 0,
         S.Result_None, "application/activity+json", "{""a"":1,""a"":2}",
         Request_Object, Tampered, Status);
      Check (Status = V2.Duplicate_JSON_Key,
             "duplicate key in decoded raw body rejected");

      V2.Encode_Acquired
        (Q.V2_Ingress, Queue_ID, "", E.Global_Scope, "",
         E.ActivityPub_HTTP_Source, "not-a-url", Created_Us, Created_Us, 0,
         S.Result_None, "application/activity+json", Activity, Request_Object,
         Tampered, Status);
      Check (Status = V2.Invalid_Auth_Context,
             "invalid verified key url rejected");
   end Check_Acquired;

   procedure Check_Negative_Canonical is
      Data     : Dasyure_JSON.Value := Data_For (E.Message_Job);
      Payload  : Unbounded_String;
      Decoded  : V2.Decoded_Envelope;
      Status   : V2.Envelope_Status;
      Bad_UID  : constant String := "a" & Character'Val (0);
   begin
      Dasyure_JSON.Set_Field (Data, "unexpected", True);
      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Message_Job, "alice",
         E.Internal_Source, "", Created_Us, Created_Us, 0, 0, S.Result_None,
         Data, Payload, Status);
      Check (Status = V2.Invalid_Field_Set,
             "closed canonical data rejects extension");

      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Message_Job, Bad_UID,
         E.Internal_Source, "", Created_Us, Created_Us, 0, 0, S.Result_None,
         Data_For (E.Message_Job), Payload, Status);
      Check (Status = V2.Invalid_User_Reference,
             "invalid canonical uid rejected");

      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.Global_Scope, E.Local_Delivery_Job, "",
         E.Legacy_Import_Source, "", Created_Us, Created_Us, 0, 0,
         S.Result_None, Data_For (E.Local_Delivery_Job), Payload, Status);
      Check (Status = V2.Invalid_Source,
             "legacy import cannot create local delivery job");

      declare
         Bad_Clear : Dasyure_JSON.Value := Data_For (E.Local_Action_Job);
         Bad_Days : Dasyure_JSON.Value := Data_For (E.Local_Action_Job);
         Good_Retention : Dasyure_JSON.Value := Data_For (E.Local_Action_Job);
      begin
         Dasyure_JSON.Set_Field (Bad_Clear, "timeline", "home");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Local_Action_Job,
            "alice", E.Internal_Source, "", Created_Us, Created_Us, 0, 0,
            S.Result_None, Bad_Clear, Payload, Status);
         Check (Status = V2.Invalid_Job_Data,
                "clear notifications must name the notifications timeline");

         Dasyure_JSON.Set_Field (Bad_Days, "action", "retention");
         Dasyure_JSON.Set_Field (Bad_Days, "timeline", "home");
         Dasyure_JSON.Set_Field (Bad_Days, "days", "0");
         Dasyure_JSON.Set_Field (Bad_Days, "locality", "all");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Local_Action_Job,
            "alice", E.Internal_Source, "", Created_Us, Created_Us, 0, 0,
            S.Result_None, Bad_Days, Payload, Status);
         Check (Status = V2.Invalid_Job_Data,
                "retention days must be canonical and positive");

         Dasyure_JSON.Set_Field (Good_Retention, "action", "retention");
         Dasyure_JSON.Set_Field (Good_Retention, "timeline", "home");
         Dasyure_JSON.Set_Field (Good_Retention, "days", "30");
         Dasyure_JSON.Set_Field (Good_Retention, "locality", "local");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Local_Action_Job,
            "alice", E.Internal_Source, "", Created_Us, Created_Us, 0, 0,
            S.Result_None, Good_Retention, Payload, Status);
         Check (Status = V2.Envelope_OK, "retention local action accepted");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.Global_Scope, E.Local_Action_Job, "",
            E.Internal_Source, "", Created_Us, Created_Us, 0, 0,
            S.Result_None, Good_Retention, Payload, Status);
         Check (Status = V2.Invalid_Job_Data,
                "user retention cannot run in global scope");
      end;

      declare
         Authored : Dasyure_JSON.Value := Data_For (E.Local_Delivery_Job);
      begin
         Dasyure_JSON.Set_Field (Authored, "timeline", "authored");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Local_Delivery_Job,
            "alice", E.Internal_Source, "", Created_Us, Created_Us, 0, 0,
            S.Result_None, Authored, Payload, Status);
         Check (Status = V2.Envelope_OK,
                "authored local delivery accepted for bound user scope");
      end;

      declare
         Fragmented : Dasyure_JSON.Value := Data_For (E.Local_Delivery_Job);
         Invalid_Fragment : Dasyure_JSON.Value :=
           Data_For (E.Local_Delivery_Job);
      begin
         Dasyure_JSON.Set_Field (Fragmented, "entry_id", "https://peer.example/activities/1#like");
         Dasyure_JSON.Set_Field (Fragmented, "object_id", "https://peer.example/objects/1#reply");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.Global_Scope,
            E.Local_Delivery_Job, "", E.Internal_Source, "", Created_Us,
            Created_Us, 0, 0, S.Result_None, Fragmented, Payload, Status);
         Check (Status = V2.Envelope_OK,
                "local delivery accepts inert ActivityPub IRI fragments");

         Dasyure_JSON.Set_Field (Invalid_Fragment, "entry_id",
           "https://peer.example/activities/1#like#again");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.Global_Scope,
            E.Local_Delivery_Job, "", E.Internal_Source, "", Created_Us,
            Created_Us, 0, 0, S.Result_None, Invalid_Fragment, Payload,
            Status);
         Check (Status = V2.Invalid_Job_Data,
                "local delivery rejects ambiguous multiple fragments");
      end;

      declare
         Requested_Home : Dasyure_JSON.Value :=
           Data_For (E.Object_Request_Job);
         Invalid_Home : Dasyure_JSON.Value :=
           Data_For (E.Object_Request_Job);
      begin
         Dasyure_JSON.Set_Field (Requested_Home, "deliver_home", True);
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope,
            E.Object_Request_Job, "alice", E.Internal_Source, "",
            Created_Us, Created_Us, 0, 0, S.Result_None, Requested_Home,
            Payload, Status);
         Check (Status = V2.Envelope_OK,
                "object request accepts typed deliver_home flag");

         Dasyure_JSON.Set_Field (Invalid_Home, "deliver_home", "true");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope,
            E.Object_Request_Job, "alice", E.Internal_Source, "",
            Created_Us, Created_Us, 0, 0, S.Result_None, Invalid_Home,
            Payload, Status);
         Check (Status = V2.Invalid_Job_Data,
                "object request rejects non-boolean deliver_home flag");
      end;

      --  Waiting carries no retry invariant of its own.  It used to be
      --  two states with opposite ones -- scheduled had never run, so
      --  its count had to be zero, and deferred was backing off, so its
      --  count had to be above zero -- and merging them into waiting
      --  left both tests in place, which refused every waiting envelope
      --  there is and with it every poll and every scheduled post.
      --  Both counts are legitimate here now, and saying so is what
      --  keeps the contradiction from coming back.
      V2.Encode_Canonical
        (Q.V2_Scheduling, Queue_ID, "", E.User_Scope, E.Message_Job, "alice",
         E.Internal_Source, "", Created_Us, Created_Us, 0, 0, S.Result_None,
         Data_For (E.Message_Job), Payload, Status);
      Check (Status = V2.Envelope_OK,
             "waiting accepts a scheduled job, which has never run");

      V2.Encode_Canonical
        (Q.V2_Scheduling, Queue_ID, "", E.User_Scope, E.Message_Job, "alice",
         E.Internal_Source, "", Created_Us, Created_Us, 1, 0, S.Result_None,
         Data_For (E.Message_Job), Payload, Status);
      Check (Status = V2.Envelope_OK,
             "waiting accepts a deferred job, which is backing off");

      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Message_Job, "alice",
         E.Internal_Source, "", Created_Us, Created_Us, 0, 0, S.Result_None,
         Data_For (E.Message_Job), Payload, Status);
      Check (Status = V2.Envelope_OK, "negative fixture encode");
      if Status = V2.Envelope_OK then
         V2.Decode
           (To_String (Payload) & ASCII.LF & ASCII.LF, Q.V2_Ready, Queue_ID,
            Decoded, Status);
         Check (Status = V2.Invalid_JSON,
                "canonical control rejects second trailing lf");
      end if;
   end Check_Negative_Canonical;

   procedure Check_URL_And_Semantic_Boundaries is
      Payload : Unbounded_String;
      Status  : V2.Envelope_Status;

      procedure Check_Actor_URL
        (URL      : String;
         Expected : V2.Envelope_Status;
         Label    : String)
      is
         Actor_Data : Dasyure_JSON.Value := Data_For (E.Actor_Refresh_Job);
      begin
         Dasyure_JSON.Set_Field (Actor_Data, "actor", URL);
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Actor_Refresh_Job,
            "alice", E.Internal_Source, "", Created_Us, Created_Us, 0, 0,
            S.Result_None, Actor_Data, Payload, Status);
         Check (Status = Expected, Label);
      end Check_Actor_URL;
   begin
      Check_Actor_URL
        ("http://127.0.0.1/actor", V2.Invalid_URI,
         "loopback IPv4 literal rejected");
      Check_Actor_URL
        ("http://2130706433/actor", V2.Invalid_URI,
         "loopback decimal IPv4 literal rejected");
      Check_Actor_URL
        ("http://017700000001/actor", V2.Invalid_URI,
         "loopback octal IPv4 literal rejected");
      Check_Actor_URL
        ("http://0x7f000001/actor", V2.Invalid_URI,
         "loopback hexadecimal IPv4 literal rejected");
      Check_Actor_URL
        ("http://192.168.2.11/actor", V2.Invalid_URI,
         "private IPv4 literal rejected");
      Check_Actor_URL
        ("http://[::1]/actor", V2.Invalid_URI,
         "loopback IPv6 literal rejected");
      Check_Actor_URL
        ("https://example.com:65536/actor", V2.Invalid_URI,
         "invalid URL authority port rejected");
      Check_Actor_URL
        ("https://93.184.216.34/actor", V2.Envelope_OK,
         "public IPv4 literal accepted lexically");

      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.Global_Scope, E.Message_Job, "",
         E.Internal_Source, "", Created_Us, Created_Us, 0, 0, S.Result_None,
         Data_For (E.Message_Job), Payload, Status);
      Check (Status = V2.Invalid_Scope,
             "scope-kind mismatch classified precisely");

      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Message_Job, "",
         E.Internal_Source, "", Created_Us, Created_Us, 0, 0, S.Result_None,
         Data_For (E.Message_Job), Payload, Status);
      Check (Status = V2.Invalid_User_Reference,
             "missing principal classified precisely");

      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Message_Job, "alice",
         E.Internal_Source, Key_ID, Created_Us, Created_Us, 0, 0,
         S.Result_None, Data_For (E.Message_Job), Payload, Status);
      Check (Status = V2.Invalid_Auth_Context,
             "forbidden internal auth classified precisely");

      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Message_Job, "alice",
         E.Internal_Source, "", Created_Us, Created_Us, 0, 1, S.Result_None,
         Data_For (E.Message_Job), Payload, Status);
      Check (Status = V2.Invalid_Sanitization_Metadata,
             "internal attempts classified precisely");

      V2.Encode_Canonical
        (Q.V2_Ready, Queue_ID, "", E.Global_Scope, E.Input_Job, "",
         E.ActivityPub_HTTP_Source, "", Created_Us, Created_Us, 0, 1,
         S.Result_None, Data_For (E.Input_Job), Payload, Status);
      Check (Status = V2.Invalid_Auth_Context,
             "missing authenticated source key classified precisely");
   end Check_URL_And_Semantic_Boundaries;

   --  last_error is written when there is one, read back as written,
   --  and absent otherwise -- so a control that waited on nothing is
   --  the same bytes an older release wrote.  An invalid one is not
   --  written at all.
   procedure Check_Last_Error is
      Payload : Unbounded_String;
      Decoded : V2.Decoded_Envelope;
      Status  : V2.Envelope_Status;

      procedure Encode (Reason : String) is
      begin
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
            Data                  => Data_For (E.Message_Job),
            Payload               => Payload,
            Status                => Status,
            Last_Error            => Reason);
      end Encode;
   begin
      Encode ("dns-unresolved mastodon.uno");
      Check (Status = V2.Envelope_OK, "last_error encoded");
      V2.Decode (To_String (Payload), Q.V2_Ready, Queue_ID, Decoded, Status);
      Check (Status = V2.Envelope_OK
             and then V2.Last_Error (Decoded) = "dns-unresolved mastodon.uno",
             "last_error read back");

      Encode ("");
      Check (Status = V2.Envelope_OK
             and then Ada.Strings.Fixed.Index (To_String (Payload),
                                               "last_error") = 0,
             "no last_error field without a reason");
      V2.Decode (To_String (Payload), Q.V2_Ready, Queue_ID, Decoded, Status);
      Check (Status = V2.Envelope_OK and then V2.Last_Error (Decoded) = "",
             "absent last_error reads empty");

      Encode ("bad" & Character'Val (10) & "line");
      Check (Status = V2.Envelope_OK
             and then Ada.Strings.Fixed.Index (To_String (Payload),
                                               "last_error") = 0,
             "an invalid last_error is not written");
      Encode ([1 .. 201 => 'x']);
      Check (Status = V2.Envelope_OK
             and then Ada.Strings.Fixed.Index (To_String (Payload),
                                               "last_error") = 0,
             "an overlong last_error is not written");
   end Check_Last_Error;

   --  "audience": true marks a best-effort copy (doc/audience.md); a
   --  delivery without it, or with it false, is a lane's as before, and
   --  a value that is not a boolean is no valid envelope.
   procedure Check_Audience is
      --  Door < 0 leaves "door" out; Reached null leaves "reached" out.
      procedure One (Value : Dasyure_JSON.Value; Valid, Marked : Boolean;
                     Label : String; Door : Integer := -1;
                     Reached : Dasyure_JSON.Value :=
                       Dasyure_JSON.Create_Null)
      is
         Data    : Dasyure_JSON.Value := Data_For (E.Output_Job);
         Payload : Unbounded_String;
         Decoded : V2.Decoded_Envelope;
         Status  : V2.Envelope_Status;
         use type Dasyure_JSON.Value_Kind;
         use type Q.V2_Lane;
      begin
         if Dasyure_JSON.Kind (Value) /= Dasyure_JSON.Null_Value then
            Dasyure_JSON.Set_Field (Data, "audience", Value);
         end if;
         if Door >= 0 then
            Dasyure_JSON.Set_Field (Data, "door", Door);
         end if;
         if Dasyure_JSON.Kind (Reached) /= Dasyure_JSON.Null_Value then
            Dasyure_JSON.Set_Field (Data, "reached", Reached);
         end if;
         V2.Encode_Canonical
           (State => Q.V2_Ready, Queue_ID => Queue_ID, Logical_ID => "",
            Scope => Scope_For (E.Output_Job),
            Kind => E.Output_Job,
            UID => UID_For (E.Output_Job, Scope_For (E.Output_Job)),
            Source => E.Internal_Source, Verified_Key_ID => "",
            Created_Us => Created_Us, Due_Us => Created_Us,
            Retry_Count => 0, Sanitization_Attempts => 0,
            Last_Result => S.Result_None, Data => Data,
            Payload => Payload, Status => Status);
         Check ((Status = V2.Envelope_OK) = Valid, "audience encode " & Label);
         if Status = V2.Envelope_OK then
            V2.Decode (To_String (Payload), Q.V2_Ready, Queue_ID, Decoded, Status);
            Check (Status = V2.Envelope_OK
                     and then V2.Is_Audience (Decoded) = Marked,
                   "audience decode " & Label);
            --  A door's control goes through the door's first lane.
            if Marked and then Door in 0 .. 3 then
               Check (V2.Destination_Lane (Decoded) = Q.V2_Lane (2 * Door),
                      "audience door lane " & Label);
            end if;
         end if;
      end One;

      Inboxes : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Bad     : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
   begin
      Dasyure_JSON.Append
        (Inboxes, Dasyure_JSON.Create ("friend.example"));
      Dasyure_JSON.Append (Bad, Dasyure_JSON.Create (True));
      One (Dasyure_JSON.Create_Null, True, False, "absent");
      One (Dasyure_JSON.Create (True), False, False, "true without door");
      One (Dasyure_JSON.Create (False), True, False, "false");
      One (Dasyure_JSON.Create ("yes"), False, False, "string");
      for Door in 0 .. 3 loop
         One (Dasyure_JSON.Create (True), True, True,
              "door" & Integer'Image (Door), Door, Inboxes);
      end loop;
      One (Dasyure_JSON.Create (True), False, False, "door 4", 4);
      One (Dasyure_JSON.Create (True), True, True, "empty reached", 1,
           Dasyure_JSON.Create_Array);
      One (Dasyure_JSON.Create (True), False, False, "reached not urls", 1,
           Bad);
      One (Dasyure_JSON.Create (True), False, False, "reached a string", 1,
           Dasyure_JSON.Create ("friend.example"));
      declare
         URLs : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      begin
         Dasyure_JSON.Append
           (URLs, Dasyure_JSON.Create ("https://friend.example/inbox"));
         One (Dasyure_JSON.Create (True), False, False,
              "reached holds hosts, not URLs", 1, URLs);
      end;
   end Check_Audience;

   --  The encoders validate the values directly instead of decoding the
   --  bytes they have just written.  The statuses are the same ones the
   --  read boundary returns for a control carrying the same values.
   procedure Check_Encoder_Metadata is
      Activity : constant String :=
        "{""id"":""https://peer.example/activities/1"",""type"":""Create""}";
      Payload : Unbounded_String;
      Status  : V2.Envelope_Status;

      procedure Expect (Expected : V2.Envelope_Status; Label : String) is
      begin
         Check (Status = Expected, Label);
         Check (Length (Payload) = 0, Label & " leaves no payload");
      end Expect;

      procedure Acquired
        (State                 : Q.V2_Spool_State := Q.V2_Ingress;
         Physical_ID           : String := Queue_ID;
         Semantic_ID           : String := "";
         Created               : Q.V2_Timestamp := Created_Us;
         Sanitization_Attempts : Natural := 0)
      is
      begin
         V2.Encode_Acquired
           (State                 => State,
            Queue_ID              => Physical_ID,
            Logical_ID            => Semantic_ID,
            Scope                 => E.Global_Scope,
            UID                   => "",
            Source                => E.ActivityPub_HTTP_Source,
            Verified_Key_ID       => Key_ID,
            Created_Us            => Created,
            Due_Us                => Created_Us,
            Sanitization_Attempts => Sanitization_Attempts,
            Last_Result           => S.Result_None,
            Content_Type          => "application/activity+json",
            Raw_Body              => Activity,
            Request               => Request_Object,
            Payload               => Payload,
            Status                => Status);
      end Acquired;

      procedure Canonical
        (Physical_ID : String := Queue_ID;
         Semantic_ID : String := "";
         Created     : Q.V2_Timestamp := Created_Us;
         Retries     : Natural := 0)
      is
      begin
         V2.Encode_Canonical
           (State                 => Q.V2_Ready,
            Queue_ID              => Physical_ID,
            Logical_ID            => Semantic_ID,
            Scope                 => E.User_Scope,
            Kind                  => E.Message_Job,
            UID                   => "alice",
            Source                => E.Internal_Source,
            Verified_Key_ID       => "",
            Created_Us            => Created,
            Due_Us                => Created_Us,
            Retry_Count           => Retries,
            Sanitization_Attempts => 0,
            Last_Result           => S.Result_None,
            Data                  => Data_For (E.Message_Job),
            Payload               => Payload,
            Status                => Status);
      end Canonical;
   begin
      Acquired (Physical_ID => "not-a-queue-id");
      Expect (V2.Invalid_Queue_ID, "acquired invalid queue id");
      Acquired (Created => Created_Us + 1);
      Expect (V2.Invalid_Timestamp, "acquired created mismatch");
      Acquired (Semantic_ID => "abc");
      Expect (V2.Invalid_Logical_ID, "acquired invalid logical id");
      Acquired (Sanitization_Attempts => 4);
      Expect (V2.Invalid_Sanitization_Metadata,
              "acquired attempts over limit");
      Acquired (State => Q.V2_Ready);
      Expect (V2.Invalid_State_Envelope, "acquired state does not allow form");

      Canonical (Physical_ID => "not-a-queue-id");
      Expect (V2.Invalid_Queue_ID, "canonical invalid queue id");
      Canonical (Created => Created_Us + 1);
      Expect (V2.Invalid_Timestamp, "canonical created mismatch");
      Canonical (Semantic_ID => "zz");
      Expect (V2.Invalid_Logical_ID, "canonical invalid logical id");
      Canonical (Retries => Q.Max_Retry_Count + 1);
      Expect (V2.Invalid_Retry_Count, "canonical retry over limit");
   end Check_Encoder_Metadata;

begin
   Check_Audience;
   for Kind in E.Job_Kind loop
      if Kind /= E.Unknown_Job then
         Check_Canonical_Kind (Kind);
      end if;
   end loop;
   Check_Acquired;
   Check_Negative_Canonical;
   Check_URL_And_Semantic_Boundaries;
   Check_Last_Error;
   Check_Encoder_Metadata;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("spool v2 envelope self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("spool v2 envelope self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Spool_V2_Envelope_Selftest;
