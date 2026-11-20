with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Sanitization_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;

procedure Stabbypossum_Spool_V2_Envelope_Selftest is
   package E renames Stabbypossum_Spool_Envelope_Helpers;
   package V2 renames Stabbypossum_Spool_Envelope.V2;
   package Q renames Stabbypossum_Spool_Helpers;
   package S renames Stabbypossum_Sanitization_Helpers;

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

   function Request_Object return Stabbypossum_JSON.Value is
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Result, "method", "POST");
      Stabbypossum_JSON.Set_Field (Result, "uri", "/inbox");
      Stabbypossum_JSON.Set_Field (Result, "path", "/inbox");
      Stabbypossum_JSON.Set_Field (Result, "host", "local.example");
      Stabbypossum_JSON.Set_Field (Result, "date", "Wed, 02 Sep 2026 21:00:00 GMT");
      Stabbypossum_JSON.Set_Field (Result, "digest", "SHA-256=example");
      Stabbypossum_JSON.Set_Field (Result, "content-type", "application/activity+json");
      Stabbypossum_JSON.Set_Field (Result, "accept", "application/activity+json");
      return Result;
   end Request_Object;

   function Message_Object return Stabbypossum_JSON.Value is
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Result, "id", "https://peer.example/objects/1");
      Stabbypossum_JSON.Set_Field (Result, "type", "Create");
      return Result;
   end Message_Object;

   function SHA256_Hex (Value : String) return String is
   begin
      return GNAT.SHA256.Digest (Value);
   end SHA256_Hex;

   function Data_For (Kind : E.Job_Kind) return Stabbypossum_JSON.Value is
      Data       : Stabbypossum_JSON.Value := Create_Object;
      Message    : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Projection : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
   begin
      case Kind is
         when E.Input_Job =>
            Stabbypossum_JSON.Set_Field (Data, "message", Message_Object);
            Stabbypossum_JSON.Set_Field (Data, "req", Request_Object);
         when E.Output_Job =>
            Stabbypossum_JSON.Set_Field (Data, "message", Message_Object);
            Stabbypossum_JSON.Set_Field (Data, "p_status", Integer'(0));
            Stabbypossum_JSON.Set_Field (Data, "no_retry", False);
            Stabbypossum_JSON.Set_Field (Data, "inbox", "https://peer.example/inbox");
            Stabbypossum_JSON.Set_Field (Data, "keyid", "https://local.example/alice");
            Stabbypossum_JSON.Set_Field (Data, "target_actor", "");
            --  As 1.4.31 and before wrote a copy to a collected inbox:
            --  still a valid control, so one left queued is delivered.
            Stabbypossum_JSON.Set_Field (Data, "broadcast", True);
         when E.Message_Job | E.Notify_Webhook_Job =>
            Stabbypossum_JSON.Set_Field (Data, "message", Message_Object);
         when E.Actor_Refresh_Job =>
            Stabbypossum_JSON.Set_Field (Data, "actor", "https://peer.example/users/alice");
         when E.Object_Request_Job | E.Collect_Outbox_Job
            | E.Collect_Replies_Job | E.Close_Question_Job
            | E.Scheduled_Job =>
            Stabbypossum_JSON.Set_Field (Data, "message", "https://peer.example/objects/1");
         when E.Verify_Links_Job =>
            Stabbypossum_JSON.Set_Field (Data, "message", "");
         when E.Webmention_Job =>
            Message := Create_Object;
            Stabbypossum_JSON.Set_Field (Message, "id", "https://peer.example/articles/1");
            Stabbypossum_JSON.Set_Field (Message, "content", "hello");
            Stabbypossum_JSON.Set_Field (Data, "message", Message);
         when E.RSS_Hashtag_Poll_Job | E.Purge_Job | E.Fsck_Job =>
            null;
         when E.Instance_Policy_Probe_Job =>
            Message := Create_Object;
            Stabbypossum_JSON.Set_Field (Message, "host", "peer.example");
            Stabbypossum_JSON.Set_Field (Data, "message", Message);
         when E.Email_Job =>
            Message := Create_Object;
            Stabbypossum_JSON.Set_Field (Message, "from", "alice@local.example");
            Stabbypossum_JSON.Set_Field (Message, "to", "bob@peer.example");
            Stabbypossum_JSON.Set_Field (Message, "body", "hello");
            Stabbypossum_JSON.Set_Field (Data, "message", Message);
         when E.Ntfy_Job =>
            Stabbypossum_JSON.Set_Field (Data, "message", "hello");
            Stabbypossum_JSON.Set_Field (Data, "config_ref", "user.json#ntfy");
         when E.Account_Import_Job =>
            Stabbypossum_JSON.Set_Field (Data, "operation", "block");
            Stabbypossum_JSON.Set_Field (Data, "account", "alice@peer.example");
            Stabbypossum_JSON.Set_Field (Data, "batch", "1790558074-0af3");
         when E.Local_Delivery_Job =>
            Projection := Create_Object;
            Stabbypossum_JSON.Set_Field (Projection, "id", "https://peer.example/objects/local-delivery");
            Stabbypossum_JSON.Set_Field (Projection, "content", "hello");
            Stabbypossum_JSON.Set_Field (Data, "operation", "upsert");
            Stabbypossum_JSON.Set_Field (Data, "timeline", "federated");
            Stabbypossum_JSON.Set_Field (Data, "entry_key", "1788361234567890-02F");
            Stabbypossum_JSON.Set_Field (Data, "mutation_key", "1788361234567890-030");
            Stabbypossum_JSON.Set_Field (Data, "entry_id", "https://peer.example/entries/local-delivery");
            Stabbypossum_JSON.Set_Field (Data, "object_id", "https://peer.example/objects/local-delivery");
            Stabbypossum_JSON.Set_Field (Data, "revision",
               SHA256_Hex (Write (Projection)));
            Stabbypossum_JSON.Set_Field (Data, "projection_kind", "status");
            Stabbypossum_JSON.Set_Field (Data, "projection", Projection);
         when E.Unknown_Job =>
            Stabbypossum_JSON.Set_Field (Data, "unexpected", True);
      end case;
      return Data;
   end Data_For;

   function Scope_For (Kind : E.Job_Kind) return E.Queue_Scope is
   begin
      if Kind in E.Message_Job | E.Actor_Refresh_Job | E.Object_Request_Job
        | E.Verify_Links_Job | E.Notify_Webhook_Job | E.Collect_Outbox_Job
        | E.Collect_Replies_Job | E.Close_Question_Job | E.Scheduled_Job
        | E.Account_Import_Job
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
      Data     : Stabbypossum_JSON.Value := Data_For (E.Message_Job);
      Payload  : Unbounded_String;
      Decoded  : V2.Decoded_Envelope;
      Status   : V2.Envelope_Status;
      Bad_UID  : constant String := "a" & Character'Val (0);
   begin
      Stabbypossum_JSON.Set_Field (Data, "unexpected", True);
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
         Authored : Stabbypossum_JSON.Value := Data_For (E.Local_Delivery_Job);
      begin
         Stabbypossum_JSON.Set_Field (Authored, "timeline", "authored");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope, E.Local_Delivery_Job,
            "alice", E.Internal_Source, "", Created_Us, Created_Us, 0, 0,
            S.Result_None, Authored, Payload, Status);
         Check (Status = V2.Envelope_OK,
                "authored local delivery accepted for bound user scope");
      end;

      declare
         Fragmented : Stabbypossum_JSON.Value := Data_For (E.Local_Delivery_Job);
         Invalid_Fragment : Stabbypossum_JSON.Value :=
           Data_For (E.Local_Delivery_Job);
      begin
         Stabbypossum_JSON.Set_Field (Fragmented, "entry_id", "https://peer.example/activities/1#like");
         Stabbypossum_JSON.Set_Field (Fragmented, "object_id", "https://peer.example/objects/1#reply");
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.Global_Scope,
            E.Local_Delivery_Job, "", E.Internal_Source, "", Created_Us,
            Created_Us, 0, 0, S.Result_None, Fragmented, Payload, Status);
         Check (Status = V2.Envelope_OK,
                "local delivery accepts inert ActivityPub IRI fragments");

         Stabbypossum_JSON.Set_Field (Invalid_Fragment, "entry_id",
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
         Requested_Home : Stabbypossum_JSON.Value :=
           Data_For (E.Object_Request_Job);
         Invalid_Home : Stabbypossum_JSON.Value :=
           Data_For (E.Object_Request_Job);
      begin
         Stabbypossum_JSON.Set_Field (Requested_Home, "deliver_home", True);
         V2.Encode_Canonical
           (Q.V2_Ready, Queue_ID, "", E.User_Scope,
            E.Object_Request_Job, "alice", E.Internal_Source, "",
            Created_Us, Created_Us, 0, 0, S.Result_None, Requested_Home,
            Payload, Status);
         Check (Status = V2.Envelope_OK,
                "object request accepts typed deliver_home flag");

         Stabbypossum_JSON.Set_Field (Invalid_Home, "deliver_home", "true");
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
         Actor_Data : Stabbypossum_JSON.Value := Data_For (E.Actor_Refresh_Job);
      begin
         Stabbypossum_JSON.Set_Field (Actor_Data, "actor", URL);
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

begin
   for Kind in E.Job_Kind loop
      if Kind /= E.Unknown_Job then
         Check_Canonical_Kind (Kind);
      end if;
   end loop;
   Check_Acquired;
   Check_Negative_Canonical;
   Check_URL_And_Semantic_Boundaries;
   Check_Last_Error;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("spool v2 envelope self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("spool v2 envelope self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Spool_V2_Envelope_Selftest;
