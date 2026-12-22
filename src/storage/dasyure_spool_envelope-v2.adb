with Ada.Strings.Fixed;
with Interfaces;

with Dasyure_Base64;
with GNAT.SHA256;
with GNAT.Sockets;

with Dasyure_Account_Import_Helpers;
with Dasyure_HTTP_Out_Helpers;
with Dasyure_IP_Safety_Helpers;
with Dasyure_Instance_Policy_Helpers;
with Dasyure_JSON_Lexical_Boundary;
with Dasyure_Local_Delivery_Helpers;
with Dasyure_URL_Helpers;

package body Dasyure_Spool_Envelope.V2 is
   use Ada.Strings.Unbounded;
   use type Interfaces.Integer_64;
   use Dasyure_JSON;
   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_JSON_Lexical_Boundary.Scan_Status;
   use type Dasyure_Local_Delivery_Helpers.Mutation_Operation;
   use type Dasyure_Local_Delivery_Helpers.Timeline_Kind;
   use type Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind;
   use type Dasyure_Spool_Envelope_Helpers.Envelope_Form;
   use type Dasyure_Spool_Envelope_Helpers.Envelope_Source;
   use type Dasyure_Spool_Envelope_Helpers.Job_Kind;
   use type Dasyure_Spool_Envelope_Helpers.Queue_Scope;
   use type Dasyure_Spool_Helpers.V2_Spool_State;

   function Empty_Envelope return Decoded_Envelope is
   begin
      return
        (Valid              => False,
         Envelope_Form      => Dasyure_Spool_Envelope_Helpers.Unknown_Form,
         Envelope_Source    =>
           Dasyure_Spool_Envelope_Helpers.Unknown_Source,
         Queue_Scope        => Dasyure_Spool_Envelope_Helpers.Unknown_Scope,
         Job_Kind           => Dasyure_Spool_Envelope_Helpers.Unknown_Job,
         Physical_ID        => Null_Unbounded_String,
         Semantic_ID        => Null_Unbounded_String,
         User_ID            => Null_Unbounded_String,
         Verified_Key       => Null_Unbounded_String,
         Created            => 0,
         Due                => 0,
         Retries            => 0,
         Sanitization_Tries => 0,
         Result             => Dasyure_Sanitization_Helpers.Result_None,
         Error_Text         => Null_Unbounded_String,
         Raw_Content_Type   => Null_Unbounded_String,
         Raw_Bytes          => Null_Unbounded_String,
         Request_Projection => Create_Null,
         Canonical_Data     => Create_Null);
   end Empty_Envelope;


   function Contains_NUL (Value : String) return Boolean is
   begin
      for Ch of Value loop
         if Ch = ASCII.NUL then
            return True;
         end if;
      end loop;
      return False;
   end Contains_NUL;

   function Is_Lower_Hex_64 (Value : String) return Boolean is
   begin
      return Value'Length = 64
        and then
          (for all Ch of Value =>
             Ch in '0' .. '9' or else Ch in 'a' .. 'f');
   end Is_Lower_Hex_64;

   function Authority_From_URL (Value : String) return String is
      Start : Natural;
   begin
      if Value'Length < 8 then
         return "";
      elsif Value (Value'First .. Value'First + 7) = "https://" then
         Start := Value'First + 8;
      elsif Value (Value'First .. Value'First + 6) = "http://" then
         Start := Value'First + 7;
      else
         return "";
      end if;
      if Start > Value'Last then
         return "";
      end if;
      for Index in Start .. Value'Last loop
         if Value (Index) in '/' | '?' | '#' then
            if Index = Start then
               return "";
            end if;
            return Value (Start .. Index - 1);
         end if;
      end loop;
      return Value (Start .. Value'Last);
   end Authority_From_URL;

   function Literal_Authority_Is_Public (Authority : String) return Boolean is
      use GNAT.Sockets;
      Bare       : constant String := Dasyure_URL_Helpers.Strip_Port (Authority);
      Is_IPv6    : constant Boolean :=
        Authority'Length > 0 and then Authority (Authority'First) = '[';
   begin
      if Is_IPv6 then
         declare
            Address : constant Inet_Addr_Type := Inet_Addr (Bare);
            Octets  : Dasyure_IP_Safety_Helpers.IPv6_Octets;
         begin
            if Address.Family /= Family_Inet6 then
               return False;
            end if;
            for Index in Octets'Range loop
               Octets (Index) := Natural (Address.Sin_V6 (Index));
            end loop;
            return not Dasyure_IP_Safety_Helpers.Is_Blocked_IPv6 (Octets);
         end;
      end if;

      if not Dasyure_Spool_Envelope_Helpers
        .Looks_Like_Legacy_IPv4_Literal (Bare)
      then
         return True;
      end if;

      declare
         Address : constant Inet_Addr_Type := Inet_Addr (Bare);
      begin
         return Address.Family = Family_Inet
           and then not Dasyure_IP_Safety_Helpers.Is_Blocked_IPv4
             (Natural (Address.Sin_V4 (1)), Natural (Address.Sin_V4 (2)),
              Natural (Address.Sin_V4 (3)), Natural (Address.Sin_V4 (4)));
      end;
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Literal_Authority_Is_Public;

   function Safe_URL (Value : String) return Boolean is
      Authority : constant String := Authority_From_URL (Value);
   begin
      return Dasyure_HTTP_Out_Helpers.Is_Safe_Remote_URL (Value)
        and then Dasyure_Spool_Envelope_Helpers.Valid_Request_Host (Authority)
        and then Literal_Authority_Is_Public (Authority);
   end Safe_URL;

   function Safe_Verified_Key_ID (Value : String) return Boolean is
      Fragment : constant Natural := Ada.Strings.Fixed.Index (Value, "#");
   begin
      if Value'Length not in
        1 .. Dasyure_Sanitization_Helpers.Max_Verified_Key_ID_Bytes
        or else not Dasyure_HTTP_Out_Helpers.Is_Safe_Header_Value
          (Value, Dasyure_Sanitization_Helpers.Max_Verified_Key_ID_Bytes)
      then
         return False;
      elsif Fragment = 0 then
         return Safe_URL (Value);
      elsif Fragment = Value'First or else Fragment = Value'Last
        or else Ada.Strings.Fixed.Index
          (Value (Fragment + 1 .. Value'Last), "#") /= 0
        or else not Safe_URL (Value (Value'First .. Fragment - 1))
      then
         return False;
      end if;

      for Index in Fragment + 1 .. Value'Last loop
         if Value (Index) = ' '
           or else Value (Index) = '\'
           or else Value (Index) = '"'
           or else Value (Index) = '<'
           or else Value (Index) = '>'
           or else Value (Index) = '`'
           or else Value (Index) = '{'
           or else Value (Index) = '}'
           or else Value (Index) = '|'
         then
            return False;
         end if;
      end loop;
      return True;
   end Safe_Verified_Key_ID;

   function Safe_Identity_IRI (Value : String) return Boolean is
      Fragment : constant Natural := Ada.Strings.Fixed.Index (Value, "#");
   begin
      if Value'Length not in
        1 .. Dasyure_Local_Delivery_Helpers.Max_Identity_Bytes
      then
         return False;
      elsif Fragment = 0 then
         return Safe_URL (Value);
      elsif Fragment = Value'First or else Fragment = Value'Last
        or else Ada.Strings.Fixed.Index
          (Value (Fragment + 1 .. Value'Last), "#") /= 0
        or else not Safe_URL (Value (Value'First .. Fragment - 1))
      then
         return False;
      end if;

      --  Local-delivery identities are never dereferenced.  ActivityPub
      --  nevertheless permits an IRI fragment (common for activity IDs), so
      --  validate the fragment as inert identity text without weakening the
      --  stricter URL policy used by outbound network jobs.
      for Index in Fragment + 1 .. Value'Last loop
         if Value (Index) = ' '
           or else Value (Index) = '\'
           or else Value (Index) = '"'
           or else Value (Index) = '<'
           or else Value (Index) = '>'
           or else Value (Index) = '`'
           or else Value (Index) = '{'
           or else Value (Index) = '}'
           or else Value (Index) = '|'
           or else Character'Pos (Value (Index)) < 32
           or else Character'Pos (Value (Index)) = 127
         then
            return False;
         end if;
      end loop;
      return True;
   end Safe_Identity_IRI;

   --  last_error is the one top-level field a control may carry or not.
   function Optional_Error (Root : Dasyure_JSON.Value) return Natural is
     (if Has_Field (Root, "last_error") then 1 else 0);

   function Object_Fields_Allowed
     (Object         : Dasyure_JSON.Value;
      Expected_Count : Natural;
      Mode           : Natural) return Boolean
   is
      Allowed : Boolean := Dasyure_JSON.Kind (Object) = Object_Value;
      Count   : Natural := 0;

      procedure Check (Name : String; Value : Dasyure_JSON.Value) is
         pragma Unreferenced (Value);
         Name_OK : Boolean := False;
      begin
         if Count < Natural'Last then
            Count := Count + 1;
         else
            Allowed := False;
         end if;

         case Mode is
            when 1 =>
               Name_OK :=
                 Name = "schema" or else Name = "form"
                 or else Name = "queue_id" or else Name = "logical_id"
                 or else Name = "scope" or else Name = "kind"
                 or else Name = "uid" or else Name = "source"
                 or else Name = "verified_key_id"
                 or else Name = "created_us" or else Name = "due_us"
                 or else Name = "retry_count"
                 or else Name = "sanitization_schema"
                 or else Name = "sanitization_attempts"
                 or else Name = "last_result" or else Name = "last_error"
                 or else Name = "raw" or else Name = "data";
            when 2 =>
               Name_OK :=
                 Name = "schema" or else Name = "form"
                 or else Name = "queue_id" or else Name = "logical_id"
                 or else Name = "scope" or else Name = "kind"
                 or else Name = "uid" or else Name = "source"
                 or else Name = "verified_key_id"
                 or else Name = "created_us" or else Name = "due_us"
                 or else Name = "retry_count"
                 or else Name = "sanitization_schema"
                 or else Name = "sanitization_attempts"
                 or else Name = "last_result" or else Name = "last_error"
                 or else Name = "data";
            when 3 =>
               Name_OK :=
                 Name = "content_type" or else Name = "body_base64"
                 or else Name = "body_sha256" or else Name = "request";
            when 4 =>
               Name_OK :=
                 Name = "method" or else Name = "uri" or else Name = "path"
                 or else Name = "host" or else Name = "date"
                 or else Name = "digest" or else Name = "content-type"
                 or else Name = "accept";
            when 5 =>
               Name_OK := Name = "id" or else Name = "content";
            when 6 =>
               Name_OK :=
                 Name = "from" or else Name = "to" or else Name = "body";
            when 7 =>
               Name_OK := Name = "host";
            when 8 =>
               Name_OK :=
                 Name = "operation" or else Name = "timeline"
                 or else Name = "entry_key" or else Name = "mutation_key"
                 or else Name = "entry_id" or else Name = "object_id"
                 or else Name = "revision"
                 or else Name = "projection_kind"
                 or else Name = "projection"
                 or else Name = "counter"
                 or else Name = "resolution";
            when 9 =>
               Name_OK :=
                 Name = "action" or else Name = "timeline"
                 or else Name = "days" or else Name = "locality";
            when others =>
               Name_OK := False;
         end case;
         if not Name_OK then
            Allowed := False;
         end if;
      end Check;
   begin
      if Dasyure_JSON.Kind (Object) /= Object_Value then
         return False;
      end if;
      Iterate (Object, Check'Access);
      return Allowed and then Count = Expected_Count;
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Object_Fields_Allowed;

   function Request_Valid
     (Request      : Dasyure_JSON.Value;
      Content_Type : String) return Boolean
   is
   begin
      if not Object_Fields_Allowed (Request, 8, 4) then
         return False;
      end if;
      return Is_String_Field (Request, "method")
        and then Is_String_Field (Request, "uri")
        and then Is_String_Field (Request, "path")
        and then Is_String_Field (Request, "host")
        and then Is_String_Field (Request, "date")
        and then Is_String_Field (Request, "digest")
        and then Is_String_Field (Request, "content-type")
        and then Is_String_Field (Request, "accept")
        and then String_Field (Request, "method") = "POST"
        and then Dasyure_Spool_Envelope_Helpers.Valid_Request_Host
          (String_Field (Request, "host"))
        and then Dasyure_Spool_Envelope_Helpers.Request_Path_Matches_URI
          (String_Field (Request, "uri"), String_Field (Request, "path"))
        and then Dasyure_HTTP_Out_Helpers.Is_Safe_Header_Value
          (String_Field (Request, "date"))
        and then Dasyure_HTTP_Out_Helpers.Is_Safe_Header_Value
          (String_Field (Request, "digest"))
        and then Dasyure_HTTP_Out_Helpers.Is_Safe_Header_Value
          (String_Field (Request, "content-type"), 256)
        and then Dasyure_HTTP_Out_Helpers.Is_Safe_Header_Value
          (String_Field (Request, "accept"))
        and then String_Field (Request, "content-type") = Content_Type
        and then Dasyure_HTTP_Out_Helpers.Is_Activity_JSON_Content_Type
          (Content_Type);
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Request_Valid;

   function Valid_Base64
     (Encoded : String;
      Decoded : out Unbounded_String) return Boolean
   is
      Padding      : Natural := 0;
      Decoded_Size : Natural;
   begin
      Decoded := Null_Unbounded_String;
      if Encoded'Length = 0 or else Encoded'Length mod 4 /= 0
        or else Encoded'Length >
          Dasyure_Sanitization_Helpers.Max_Acquired_Base64_Bytes
      then
         return False;
      end if;

      if Encoded (Encoded'Last) = '=' then
         Padding := 1;
         if Encoded'Length >= 2
           and then Encoded (Encoded'Last - 1) = '='
         then
            Padding := 2;
         end if;
      end if;
      for Index in Encoded'Range loop
         if Encoded (Index) = '=' then
            if Index < Encoded'Last - Padding + 1 then
               return False;
            end if;
         elsif not (Encoded (Index) in 'A' .. 'Z'
                    or else Encoded (Index) in 'a' .. 'z'
                    or else Encoded (Index) in '0' .. '9'
                    or else Encoded (Index) in '+' | '/')
         then
            return False;
         end if;
      end loop;

      Decoded_Size := (Encoded'Length / 4) * 3 - Padding;
      if Decoded_Size >
        Dasyure_Sanitization_Helpers.Max_ActivityPub_Raw_Body_Bytes
      then
         return False;
      end if;

      Decoded := To_Unbounded_String (Dasyure_Base64.Decode (Encoded));
      return Length (Decoded) = Decoded_Size
        and then Dasyure_Base64.Encode (To_String (Decoded)) = Encoded;
   exception
      when Storage_Error =>
         raise;
      when others =>
         Decoded := Null_Unbounded_String;
         return False;
   end Valid_Base64;

   function Data_Fields_Allowed
     (Data : Dasyure_JSON.Value;
      Kind : Dasyure_Spool_Envelope_Helpers.Job_Kind) return Boolean
   is
      Allowed : Boolean := Dasyure_JSON.Kind (Data) = Object_Value;
      Count   : Natural := 0;

      procedure Check (Name : String; Value : Dasyure_JSON.Value) is
         pragma Unreferenced (Value);
         Name_OK : Boolean := False;
      begin
         if Count < Natural'Last then
            Count := Count + 1;
         else
            Allowed := False;
         end if;
         case Kind is
            when Dasyure_Spool_Envelope_Helpers.Input_Job =>
               Name_OK := Name = "message" or else Name = "req"
                 or else Name = "validation"  -- added by the validation stage
                 or else Name = "rate";  -- and by rate, see the policy gate
            when Dasyure_Spool_Envelope_Helpers.Output_Job =>
               Name_OK :=
                 Name = "message" or else Name = "p_status"
                 or else Name = "no_retry" or else Name = "inbox"
                 or else Name = "keyid" or else Name = "target_actor"
                 --  Written by releases up to 1.4.31 on a copy sent to a
                 --  collected shared inbox; read by nothing now, and kept
                 --  valid so such a copy still queued is delivered.
                 or else Name = "broadcast"
                 or else Name = "audience" or else Name = "door"
                 or else Name = "reached"
                 or else Name = "rate";  -- added by rate, see the policy gate
            when Dasyure_Spool_Envelope_Helpers.Message_Job
               | Dasyure_Spool_Envelope_Helpers.Notify_Webhook_Job =>
               Name_OK := Name = "message";
            when Dasyure_Spool_Envelope_Helpers.Actor_Refresh_Job =>
               Name_OK := Name = "actor";
            when Dasyure_Spool_Envelope_Helpers.Object_Request_Job
               => Name_OK := Name = "message" or else Name = "deliver_home";
            when Dasyure_Spool_Envelope_Helpers.Verify_Links_Job
               | Dasyure_Spool_Envelope_Helpers.Collect_Outbox_Job
               | Dasyure_Spool_Envelope_Helpers.Collect_Replies_Job
               | Dasyure_Spool_Envelope_Helpers.Close_Question_Job
               | Dasyure_Spool_Envelope_Helpers.Scheduled_Job
               | Dasyure_Spool_Envelope_Helpers.Webmention_Job
               | Dasyure_Spool_Envelope_Helpers.Email_Job =>
               Name_OK := Name = "message";
            when Dasyure_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job
               | Dasyure_Spool_Envelope_Helpers.Purge_Job
               | Dasyure_Spool_Envelope_Helpers.Fsck_Job =>
               Name_OK := False;
            when Dasyure_Spool_Envelope_Helpers.Instance_Policy_Probe_Job =>
               Name_OK := Name = "message";
            when Dasyure_Spool_Envelope_Helpers.Ntfy_Job =>
               Name_OK := Name = "message" or else Name = "config_ref";
            when Dasyure_Spool_Envelope_Helpers.Local_Delivery_Job =>
               Name_OK :=
                 Name = "operation" or else Name = "timeline"
                 or else Name = "entry_key" or else Name = "mutation_key"
                 or else Name = "entry_id" or else Name = "object_id"
                 or else Name = "revision"
                 or else Name = "projection_kind"
                 or else Name = "projection"
                 or else Name = "counter"
                 or else Name = "resolution";
            when Dasyure_Spool_Envelope_Helpers.Account_Import_Job =>
               Name_OK :=
                 Name = "operation" or else Name = "account"
                 or else Name = "batch";
            when Dasyure_Spool_Envelope_Helpers.Local_Action_Job =>
               Name_OK :=
                 Name = "action" or else Name = "timeline"
                 or else Name = "days" or else Name = "locality";
            when Dasyure_Spool_Envelope_Helpers.Unknown_Job =>
               Name_OK := False;
         end case;
         if not Name_OK then
            Allowed := False;
         end if;
      end Check;
   begin
      if Dasyure_JSON.Kind (Data) /= Object_Value then
         return False;
      end if;
      Iterate (Data, Check'Access);
      if not Allowed then
         return False;
      end if;

      case Kind is
         when Dasyure_Spool_Envelope_Helpers.Input_Job =>
            --  message and req, plus "validation" and "rate" when set.
            return Count in 2 .. 4;
         when Dasyure_Spool_Envelope_Helpers.Output_Job =>
            --  Five fields, plus "target_actor", "broadcast", "rate", and
            --  "audience", "door" and "reached" when set.
            return Count in 5 .. 11;
         when Dasyure_Spool_Envelope_Helpers.Message_Job
            | Dasyure_Spool_Envelope_Helpers.Actor_Refresh_Job
            | Dasyure_Spool_Envelope_Helpers.Verify_Links_Job
            | Dasyure_Spool_Envelope_Helpers.Notify_Webhook_Job
            | Dasyure_Spool_Envelope_Helpers.Collect_Outbox_Job
            | Dasyure_Spool_Envelope_Helpers.Collect_Replies_Job
            | Dasyure_Spool_Envelope_Helpers.Close_Question_Job
            | Dasyure_Spool_Envelope_Helpers.Scheduled_Job
            | Dasyure_Spool_Envelope_Helpers.Webmention_Job
            | Dasyure_Spool_Envelope_Helpers.Instance_Policy_Probe_Job
            | Dasyure_Spool_Envelope_Helpers.Email_Job =>
            return Count = 1;
         when Dasyure_Spool_Envelope_Helpers.Object_Request_Job =>
            return Count in 1 .. 2;
         when Dasyure_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job
            | Dasyure_Spool_Envelope_Helpers.Purge_Job
            | Dasyure_Spool_Envelope_Helpers.Fsck_Job =>
            return Count = 0;
         when Dasyure_Spool_Envelope_Helpers.Ntfy_Job =>
            return Count = 2;
         when Dasyure_Spool_Envelope_Helpers.Local_Delivery_Job =>
            --  Nine fields, plus "counter" for a counter delta and
            --  "resolution" for a deferred lookup.
            return Count in 9 .. 11;
         when Dasyure_Spool_Envelope_Helpers.Account_Import_Job =>
            return Count = 3;
         when Dasyure_Spool_Envelope_Helpers.Local_Action_Job =>
            --  A clear names its action and timeline; a retention its
            --  action, timeline, days and locality.
            return Count in 2 | 4;
         when Dasyure_Spool_Envelope_Helpers.Unknown_Job =>
            return False;
      end case;
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Data_Fields_Allowed;

   function Local_Delivery_Data_Valid
     (Data  : Dasyure_JSON.Value;
      Scope : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      UID   : String) return Boolean
   is
      Timeline   : Dasyure_Local_Delivery_Helpers.Timeline_Kind;
      Projection : Dasyure_Local_Delivery_Helpers.Projection_Kind;
      Operation  : Dasyure_Local_Delivery_Helpers.Mutation_Operation;
      Projection_JSON : Dasyure_JSON.Value;
      Projection_Text : Unbounded_String;
      Is_Empty : Boolean;
      Has_Counter : constant Boolean := Has_Field (Data, "counter");
      Has_Resolution : constant Boolean := Has_Field (Data, "resolution");
      Counter_Kind : Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind :=
        Dasyure_Local_Delivery_Helpers.No_Counter;
      Counter_Value : Unbounded_String;
      Resolution : Dasyure_Local_Delivery_Helpers.Resolution_Mode :=
        Dasyure_Local_Delivery_Helpers.Explicit_Resolution;
   begin
      --  A counter delta carries the optional tenth field "counter"; a
      --  deferred lookup carries the optional field "resolution".
      if not Object_Fields_Allowed
        (Data,
         9 + (if Has_Counter then 1 else 0)
           + (if Has_Resolution then 1 else 0),
         8)
      then
         return False;
      end if;
      if Has_Resolution then
         if not Is_String_Field (Data, "resolution") then
            return False;
         end if;
         declare
            Name : constant String := String_Field (Data, "resolution");
         begin
            if not Dasyure_Local_Delivery_Helpers.Valid_Resolution_Name (Name)
            then
               return False;
            end if;
            Resolution :=
              Dasyure_Local_Delivery_Helpers.Resolution_From_Name (Name);
         end;
      end if;
      if Has_Counter then
         declare
            Counter : constant Dasyure_JSON.Value := Field (Data, "counter");
         begin
            if Dasyure_JSON.Kind (Counter) /= Object_Value
              or else Length (Counter) /= 2
              or else not Is_String_Field (Counter, "kind")
              or else not Is_String_Field (Counter, "value")
            then
               return False;
            end if;
            Counter_Kind := Dasyure_Local_Delivery_Helpers.Counter_From_Name
              (String_Field (Counter, "kind"));
            if Counter_Kind = Dasyure_Local_Delivery_Helpers.No_Counter then
               return False;
            end if;
            Counter_Value := To_Unbounded_String (String_Field (Counter, "value"));
         end;
      end if;
      if not Is_String_Field (Data, "operation")
        or else not Is_String_Field (Data, "timeline")
        or else not Is_String_Field (Data, "entry_key")
        or else not Is_String_Field (Data, "mutation_key")
        or else not Is_String_Field (Data, "entry_id")
        or else not Is_String_Field (Data, "object_id")
        or else not Is_String_Field (Data, "revision")
        or else not Is_String_Field (Data, "projection_kind")
        or else not Has_Field (Data, "projection")
        or else Dasyure_JSON.Kind (Field (Data, "projection")) /= Object_Value
      then
         return False;
      end if;

      declare
         Timeline_Name   : constant String := String_Field (Data, "timeline");
         Projection_Name : constant String :=
           String_Field (Data, "projection_kind");
         Operation_Name  : constant String := String_Field (Data, "operation");
      begin
         if Timeline_Name = "federated" then
            Timeline := Dasyure_Local_Delivery_Helpers.Federated_Timeline;
         elsif Timeline_Name = "home" then
            Timeline := Dasyure_Local_Delivery_Helpers.Home_Timeline;
         elsif Timeline_Name = "notifications" then
            Timeline := Dasyure_Local_Delivery_Helpers.Notifications_Timeline;
         elsif Timeline_Name = "groups" then
            Timeline := Dasyure_Local_Delivery_Helpers.Groups_Timeline;
         elsif Timeline_Name = "authored" then
            Timeline := Dasyure_Local_Delivery_Helpers.Authored_Timeline;
         else
            return False;
         end if;
         if Projection_Name = "status" then
            Projection := Dasyure_Local_Delivery_Helpers.Status_Projection;
         elsif Projection_Name = "notification" then
            Projection :=
              Dasyure_Local_Delivery_Helpers.Notification_Projection;
         else
            return False;
         end if;
         if Operation_Name = "upsert" then
            Operation := Dasyure_Local_Delivery_Helpers.Upsert_Operation;
         elsif Operation_Name = "delete" then
            Operation := Dasyure_Local_Delivery_Helpers.Delete_Operation;
         else
            return False;
         end if;
      end;

      if (Timeline = Dasyure_Local_Delivery_Helpers.Federated_Timeline
          and then
            (Scope /= Dasyure_Spool_Envelope_Helpers.Global_Scope
             or else UID /= ""))
        or else
          (Timeline /= Dasyure_Local_Delivery_Helpers.Federated_Timeline
           and then
             (Scope /= Dasyure_Spool_Envelope_Helpers.User_Scope
              or else UID = ""))
      then
         return False;
      end if;

      Projection_JSON := Field (Data, "projection");
      Projection_Text :=
        To_Unbounded_String (Write (Projection_JSON));
      Is_Empty := Length (Projection_JSON) = 0;
      if not Dasyure_Local_Delivery_Helpers.Mutation_Shape_Valid
        (Operation            => Operation,
         Timeline             => Timeline,
         Projection           => Projection,
         Entry_Key            => String_Field (Data, "entry_key"),
         Mutation_Key         => String_Field (Data, "mutation_key"),
         Entry_ID_Length      => String_Field (Data, "entry_id")'Length,
         Object_ID_Length     => String_Field (Data, "object_id")'Length,
         Revision             => String_Field (Data, "revision"),
         Projection_Is_Object => True,
         Projection_Is_Empty  => Is_Empty,
         Projection_Bytes     => Length (Projection_Text),
         Counter_Kind         => Counter_Kind,
         Counter_Value_Length => Length (Counter_Value),
         Resolution           => Resolution)
      then
         return False;
      end if;

      return Safe_Identity_IRI (String_Field (Data, "entry_id"))
        and then Safe_Identity_IRI (String_Field (Data, "object_id"))
        and then
          (Operation = Dasyure_Local_Delivery_Helpers.Delete_Operation
           or else Has_Counter
           or else
             String_Field (Data, "revision") =
               GNAT.SHA256.Digest (To_String (Projection_Text)));
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Local_Delivery_Data_Valid;

   function Valid_Retention_Days (Value : String) return Boolean is
      Number : Natural := 0;
   begin
      if Value'Length = 0 or else Value'Length > 5
        or else Value (Value'First) = '0'
      then
         return False;
      end if;
      for Ch of Value loop
         if Ch not in '0' .. '9' then
            return False;
         end if;
         Number := Number * 10 + (Character'Pos (Ch) - Character'Pos ('0'));
         if Number > 36_500 then
            return False;
         end if;
      end loop;
      return Number >= 1;
   end Valid_Retention_Days;

   function Local_Action_Data_Valid
     (Data  : Dasyure_JSON.Value;
      Scope : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      UID   : String) return Boolean
   is
      Action   : Unbounded_String;
      Timeline : Unbounded_String;
      Local    : Boolean := False;
   begin
      if not Is_String_Field (Data, "action")
        or else not Is_String_Field (Data, "timeline")
      then
         return False;
      end if;
      Action := To_Unbounded_String (String_Field (Data, "action"));
      Timeline := To_Unbounded_String (String_Field (Data, "timeline"));

      if To_String (Action) = "clear_notifications" then
         if not Object_Fields_Allowed (Data, 2, 9) then
            return False;
         end if;
         return To_String (Timeline) = "notifications"
           and then Scope = Dasyure_Spool_Envelope_Helpers.User_Scope
           and then UID /= "";
      elsif To_String (Action) = "retention" then
         if not Object_Fields_Allowed (Data, 4, 9)
           or else not Is_String_Field (Data, "days")
           or else not Is_String_Field (Data, "locality")
         then
            return False;
         end if;
         if To_String (Timeline) = "federated" then
            if Scope /= Dasyure_Spool_Envelope_Helpers.Global_Scope
              or else UID /= ""
            then
               return False;
            end if;
         elsif To_String (Timeline) in
           "home" | "notifications" | "groups" | "authored"
         then
            if Scope /= Dasyure_Spool_Envelope_Helpers.User_Scope
              or else UID = ""
            then
               return False;
            end if;
         else
            return False;
         end if;
         Local := String_Field (Data, "locality") in
           "all" | "local" | "remote";
         return Local
           and then Valid_Retention_Days (String_Field (Data, "days"));
      else
         return False;
      end if;
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Local_Action_Data_Valid;

   --  Audience's "reached": the hosts the social network took the post
   --  to, so audience skips them.  At most 4096, and 128 KiB in all, so
   --  the control stays well within the spool's size.
   function Strings_Array (Item : Dasyure_JSON.Value) return Boolean is
      Bytes : Natural := 0;
   begin
      if Dasyure_JSON.Kind (Item) /= Array_Value
        or else Dasyure_JSON.Length (Item) > 4_096
      then
         return False;
      end if;
      for I in 1 .. Dasyure_JSON.Length (Item) loop
         if Dasyure_JSON.Kind (Dasyure_JSON.Element (Item, I))
           /= String_Value
         then
            return False;
         end if;
         declare
            Host : constant String :=
              Dasyure_JSON.Get (Dasyure_JSON.Element (Item, I));
         begin
            if Host'Length not in 1 .. 253 then
               return False;
            end if;
            for C of Host loop
               if C not in 'a' .. 'z' | '0' .. '9' | '.' | '-' then
                  return False;
               end if;
            end loop;
            Bytes := Bytes + Host'Length;
            if Bytes > 131_072 then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Strings_Array;

   function Job_Data_Valid
     (Data  : Dasyure_JSON.Value;
      Kind  : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      Scope : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      UID   : String) return Boolean
   is
      Message : Dasyure_JSON.Value := Create_Null;
   begin
      if not Data_Fields_Allowed (Data, Kind) then
         return False;
      end if;
      case Kind is
         when Dasyure_Spool_Envelope_Helpers.Input_Job =>
            return Dasyure_JSON.Kind (Field (Data, "message")) = Object_Value
              and then
                (not Has_Field (Data, "validation")
                 or else Dasyure_JSON.Kind (Field (Data, "validation")) = Object_Value)
              and then
                (not Has_Field (Data, "rate")
                 or else Dasyure_JSON.Kind (Field (Data, "rate")) = Object_Value)
              and then Request_Valid
                (Field (Data, "req"), String_Field (Field (Data, "req"),
                                                 "content-type"));
         when Dasyure_Spool_Envelope_Helpers.Output_Job =>
            return Dasyure_JSON.Kind (Field (Data, "message")) = Object_Value
              and then Is_Integer_Field (Data, "p_status")
              and then Integer_64_Field (Data, "p_status") >= 0
              and then Is_Boolean_Field (Data, "no_retry")
              and then
                (not Has_Field (Data, "broadcast")
                 or else Is_Boolean_Field (Data, "broadcast"))
              and then
                (not Has_Field (Data, "audience")
                 or else Is_Boolean_Field (Data, "audience"))
              --  An audience control names its door and the servers the
              --  social network already reached (doc/audience.md).
              and then
                (not Has_Field (Data, "door")
                 or else (Is_Integer_Field (Data, "door")
                          and then Integer_64_Field (Data, "door") in 0 .. 3))
              --  An audience control without its door has nowhere to go.
              and then
                (not Is_Boolean_Field (Data, "audience")
                 or else not Get (Field (Data, "audience"))
                 or else Has_Field (Data, "door"))
              and then
                (not Has_Field (Data, "reached")
                 or else Strings_Array (Field (Data, "reached")))
              and then
                (not Has_Field (Data, "rate")
                 or else Dasyure_JSON.Kind (Field (Data, "rate")) = Object_Value)
              and then Is_String_Field (Data, "inbox")
              and then Safe_URL (String_Field (Data, "inbox"))
              and then Is_String_Field (Data, "keyid")
              and then Safe_URL (String_Field (Data, "keyid"))
              and then
                (not Has_Field (Data, "target_actor")
                 or else
                   (Is_String_Field (Data, "target_actor")
                    and then
                      (String_Field (Data, "target_actor") = ""
                       or else Safe_URL
                         (String_Field (Data, "target_actor")))));
         when Dasyure_Spool_Envelope_Helpers.Message_Job
            | Dasyure_Spool_Envelope_Helpers.Notify_Webhook_Job =>
            return Dasyure_JSON.Kind (Field (Data, "message")) = Object_Value;
         when Dasyure_Spool_Envelope_Helpers.Actor_Refresh_Job =>
            return Is_String_Field (Data, "actor")
              and then Safe_URL (String_Field (Data, "actor"));
         when Dasyure_Spool_Envelope_Helpers.Object_Request_Job
            =>
            return Is_String_Field (Data, "message")
              and then Safe_URL (String_Field (Data, "message"))
              and then
                (not Has_Field (Data, "deliver_home")
                 or else Dasyure_JSON.Kind (Field (Data, "deliver_home")) = Boolean_Value);
         when Dasyure_Spool_Envelope_Helpers.Collect_Outbox_Job
            | Dasyure_Spool_Envelope_Helpers.Collect_Replies_Job
            | Dasyure_Spool_Envelope_Helpers.Close_Question_Job
            | Dasyure_Spool_Envelope_Helpers.Scheduled_Job =>
            return Is_String_Field (Data, "message")
              and then Safe_URL (String_Field (Data, "message"));
         when Dasyure_Spool_Envelope_Helpers.Verify_Links_Job =>
            return Is_String_Field (Data, "message")
              and then String_Field (Data, "message") = "";
         when Dasyure_Spool_Envelope_Helpers.Webmention_Job =>
            Message := Field (Data, "message");
            return Object_Fields_Allowed (Message, 2, 5)
              and then Is_String_Field (Message, "id")
              and then Safe_URL (String_Field (Message, "id"))
              and then Is_String_Field (Message, "content")
              and then String_Field (Message, "content")'Length <= 65_536
              and then not Contains_NUL (String_Field (Message, "content"));
         when Dasyure_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job
            | Dasyure_Spool_Envelope_Helpers.Purge_Job
            | Dasyure_Spool_Envelope_Helpers.Fsck_Job =>
            return Length (Data) = 0;
         when Dasyure_Spool_Envelope_Helpers.Instance_Policy_Probe_Job =>
            Message := Field (Data, "message");
            return Object_Fields_Allowed (Message, 1, 7)
              and then Is_String_Field (Message, "host")
              and then Dasyure_Instance_Policy_Helpers.Valid_Probe_Host
                (String_Field (Message, "host"));
         when Dasyure_Spool_Envelope_Helpers.Email_Job =>
            Message := Field (Data, "message");
            return Object_Fields_Allowed (Message, 3, 6)
              and then Is_String_Field (Message, "from")
              and then Is_String_Field (Message, "to")
              and then Is_String_Field (Message, "body")
              and then String_Field (Message, "from")'Length in 1 .. 320
              and then String_Field (Message, "to")'Length in 1 .. 320
              and then String_Field (Message, "body")'Length <= 65_536
              and then Dasyure_HTTP_Out_Helpers.Is_Safe_Header_Value
                (String_Field (Message, "from"), 320)
              and then Dasyure_HTTP_Out_Helpers.Is_Safe_Header_Value
                (String_Field (Message, "to"), 320)
              and then not Contains_NUL (String_Field (Message, "body"));
         when Dasyure_Spool_Envelope_Helpers.Ntfy_Job =>
            return Is_String_Field (Data, "message")
              and then String_Field (Data, "message")'Length <= 65_536
              and then not Contains_NUL (String_Field (Data, "message"))
              and then Is_String_Field (Data, "config_ref")
              and then String_Field (Data, "config_ref") = "user.json#ntfy";
         when Dasyure_Spool_Envelope_Helpers.Local_Delivery_Job =>
            return Local_Delivery_Data_Valid (Data, Scope, UID);
         when Dasyure_Spool_Envelope_Helpers.Account_Import_Job =>
            return Is_String_Field (Data, "operation")
              and then Dasyure_Account_Import_Helpers.Valid_Operation
                (String_Field (Data, "operation"))
              and then Is_String_Field (Data, "batch")
              and then Dasyure_Account_Import_Helpers.Valid_Batch
                (String_Field (Data, "batch"))
              and then Is_String_Field (Data, "account")
              and then Dasyure_Account_Import_Helpers.Valid_Account
                (String_Field (Data, "account"));
         when Dasyure_Spool_Envelope_Helpers.Local_Action_Job =>
            return Local_Action_Data_Valid (Data, Scope, UID);
         when Dasyure_Spool_Envelope_Helpers.Unknown_Job =>
            return False;
      end case;
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Job_Data_Valid;

   function Job_Data_Status
     (Data  : Dasyure_JSON.Value;
      Kind  : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      Scope : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      UID   : String) return Envelope_Status
   is
   begin
      if Dasyure_JSON.Kind (Data) /= Object_Value then
         return Wrong_Field_Type;
      elsif not Data_Fields_Allowed (Data, Kind) then
         return Invalid_Field_Set;
      elsif Job_Data_Valid (Data, Kind, Scope, UID) then
         return Envelope_OK;
      end if;

      case Kind is
         when Dasyure_Spool_Envelope_Helpers.Input_Job =>
            if not Has_Field (Data, "message")
              or else Dasyure_JSON.Kind (Field (Data, "message")) /= Object_Value
            then
               return Invalid_Activity;
            else
               return Invalid_Request;
            end if;
         when Dasyure_Spool_Envelope_Helpers.Output_Job =>
            if not Has_Field (Data, "message")
              or else Dasyure_JSON.Kind (Field (Data, "message")) /= Object_Value
            then
               return Invalid_Activity;
            elsif (Is_String_Field (Data, "inbox")
                   and then not Safe_URL (String_Field (Data, "inbox")))
              or else (Is_String_Field (Data, "keyid")
                       and then not Safe_URL (String_Field (Data, "keyid")))
              or else (Is_String_Field (Data, "target_actor")
                       and then String_Field (Data, "target_actor") /= ""
                       and then not Safe_URL
                         (String_Field (Data, "target_actor")))
            then
               return Invalid_URI;
            else
               return Invalid_Job_Data;
            end if;
         when Dasyure_Spool_Envelope_Helpers.Message_Job
            | Dasyure_Spool_Envelope_Helpers.Notify_Webhook_Job =>
            return Invalid_Activity;
         when Dasyure_Spool_Envelope_Helpers.Actor_Refresh_Job =>
            return Invalid_URI;
         when Dasyure_Spool_Envelope_Helpers.Object_Request_Job =>
            if Is_String_Field (Data, "message")
              and then Safe_URL (String_Field (Data, "message"))
            then
               return Invalid_Job_Data;
            else
               return Invalid_URI;
            end if;
         when Dasyure_Spool_Envelope_Helpers.Collect_Outbox_Job
            | Dasyure_Spool_Envelope_Helpers.Collect_Replies_Job
            | Dasyure_Spool_Envelope_Helpers.Close_Question_Job
            | Dasyure_Spool_Envelope_Helpers.Scheduled_Job =>
            return Invalid_URI;
         when Dasyure_Spool_Envelope_Helpers.Webmention_Job =>
            return Invalid_URI;
         when Dasyure_Spool_Envelope_Helpers.Instance_Policy_Probe_Job =>
            return Invalid_Host;
         when Dasyure_Spool_Envelope_Helpers.Local_Delivery_Job
            | Dasyure_Spool_Envelope_Helpers.Account_Import_Job
            | Dasyure_Spool_Envelope_Helpers.Local_Action_Job =>
            return Invalid_Job_Data;
         when Dasyure_Spool_Envelope_Helpers.Verify_Links_Job
            | Dasyure_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job
            | Dasyure_Spool_Envelope_Helpers.Purge_Job
            | Dasyure_Spool_Envelope_Helpers.Fsck_Job
            | Dasyure_Spool_Envelope_Helpers.Email_Job
            | Dasyure_Spool_Envelope_Helpers.Ntfy_Job =>
            return Invalid_Job_Data;
         when Dasyure_Spool_Envelope_Helpers.Unknown_Job =>
            return Unknown_Kind;
      end case;
   exception
      when others =>
         return Operational_Error;
   end Job_Data_Status;

   function Envelope_Semantics_Status
     (State                 : Dasyure_Spool_Helpers.V2_Spool_State;
      Form                  : Dasyure_Spool_Envelope_Helpers.Envelope_Form;
      Source                : Dasyure_Spool_Envelope_Helpers.Envelope_Source;
      Scope                 : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      Kind                  : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      UID_Length            : Natural;
      Verified_Key_Length   : Natural;
      Logical_ID            : String;
      Sanitization_Schema   : Natural;
      Sanitization_Attempts : Natural) return Envelope_Status
   is
      use Dasyure_Spool_Envelope_Helpers;
   begin
      if not V2_State_Allows_Form (State, Form) then
         return Invalid_State_Envelope;
      elsif not V2_Source_Allows_Form (Source, Form)
        or else not V2_Source_Allows_Kind (Source, Kind)
      then
         return Invalid_Source;
      elsif not Scope_Allows_Kind (Scope, Kind) then
         return Invalid_Scope;
      elsif (Requires_User_Reference (Kind, Scope) and then UID_Length = 0)
        or else
          (not Requires_User_Reference (Kind, Scope) and then UID_Length /= 0)
      then
         return Invalid_User_Reference;
      elsif not V2_Authentication_Context_Valid
        (Source, Verified_Key_Length)
      then
         return Invalid_Auth_Context;
      elsif not Dasyure_Spool_Helpers.Valid_V2_Logical_ID (Logical_ID) then
         return Invalid_Logical_ID;
      elsif Form = Acquired_Form then
         if Sanitization_Schema /= 0
           or else Sanitization_Attempts > Max_Sanitization_Attempts
         then
            return Invalid_Sanitization_Metadata;
         end if;
      elsif Sanitization_Schema /= Current_Sanitization_Schema
        or else
          (Source = ActivityPub_HTTP_Source
           and then Sanitization_Attempts not in 1 .. Max_Sanitization_Attempts)
        or else
          (Source = Legacy_Import_Source
           and then Sanitization_Attempts > Max_Sanitization_Attempts)
        or else
          (Source in ActivityPub_Derived_Source | Internal_Source
           and then Sanitization_Attempts /= 0)
      then
         return Invalid_Sanitization_Metadata;
      end if;
      return Envelope_OK;
   end Envelope_Semantics_Status;

   --  The metadata checks both boundaries share: Decode from untrusted
   --  bytes, the encoders from the values they were given.  Keeping one
   --  rule here is what lets an encoder validate its result without
   --  serialising it and decoding it back again.
   function Envelope_Metadata_Status
     (State                      : Dasyure_Spool_Helpers.V2_Spool_State;
      Form                       : Dasyure_Spool_Envelope_Helpers.Envelope_Form;
      Physical_ID                : String;
      Expected_Queue_ID          : String;
      Logical_ID                 : String;
      Scope                      :
        Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      Kind                       : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      UID                        : String;
      Source                     :
        Dasyure_Spool_Envelope_Helpers.Envelope_Source;
      Verified_Key_ID            : String;
      Created_Value              : Interfaces.Integer_64;
      Due_Value                  : Interfaces.Integer_64;
      Retry_Value                : Interfaces.Integer_64;
      Sanitization_Schema_Value  : Interfaces.Integer_64;
      Sanitization_Attempts_Value : Interfaces.Integer_64;
      Last_Result_Name           : String) return Envelope_Status
   is
      Physical_Meta : constant
        Dasyure_Spool_Helpers.V2_Queue_ID_Metadata :=
          Dasyure_Spool_Helpers.Parse_V2_Queue_ID (Physical_ID);
   begin
      if not Physical_Meta.Valid
        or else
          (Expected_Queue_ID /= ""
           and then
             (not Dasyure_Spool_Helpers.Valid_V2_Queue_ID
                (Expected_Queue_ID)
              or else Expected_Queue_ID /= Physical_ID))
      then
         return Invalid_Queue_ID;
      elsif not Dasyure_Spool_Helpers.Valid_V2_Logical_ID (Logical_ID) then
         return Invalid_Logical_ID;
      elsif Scope = Dasyure_Spool_Envelope_Helpers.Unknown_Scope then
         return Invalid_Scope;
      elsif Kind = Dasyure_Spool_Envelope_Helpers.Unknown_Job then
         return Unknown_Kind;
      elsif Source = Dasyure_Spool_Envelope_Helpers.Unknown_Source then
         return Invalid_Source;
      elsif Created_Value not in 0 ..
        Interfaces.Integer_64 (Dasyure_Spool_Helpers.V2_Timestamp_Max)
        or else Due_Value not in 0 ..
          Interfaces.Integer_64 (Dasyure_Spool_Helpers.V2_Timestamp_Max)
        or else Created_Value /=
          Interfaces.Integer_64 (Physical_Meta.Timestamp_Us)
      then
         return Invalid_Timestamp;
      elsif Retry_Value < 0
        or else Retry_Value >
          Interfaces.Integer_64 (Dasyure_Spool_Helpers.Max_Retry_Count)
      then
         return Invalid_Retry_Count;
      elsif Sanitization_Schema_Value < 0
        or else Sanitization_Schema_Value >
          Interfaces.Integer_64 (Natural'Last)
        or else Sanitization_Attempts_Value < 0
        or else Sanitization_Attempts_Value >
          Interfaces.Integer_64 (Natural'Last)
      then
         return Invalid_Sanitization_Metadata;
      elsif not Dasyure_Sanitization_Helpers.Valid_Last_Result_Name
        (Last_Result_Name)
      then
         return Invalid_Last_Result;
      end if;

      declare
         Retries : constant Natural := Natural (Retry_Value);
         Schema : constant Natural := Natural (Sanitization_Schema_Value);
         Attempts : constant Natural :=
           Natural (Sanitization_Attempts_Value);
         Status : Envelope_Status;
      begin
         Status := Envelope_Semantics_Status
           (State                 => State,
            Form                  => Form,
            Source                => Source,
            Scope                 => Scope,
            Kind                  => Kind,
            UID_Length            => UID'Length,
            Verified_Key_Length   => Verified_Key_ID'Length,
            Logical_ID            => Logical_ID,
            Sanitization_Schema   => Schema,
            Sanitization_Attempts => Attempts);
         if Status /= Envelope_OK then
            return Status;
         --  Waiting carries no retry invariant of its own.  It used
         --  to be two states with opposite ones -- scheduled was a
         --  job that had never run, so its count had to be zero,
         --  and deferred was one backing off, so its count had to
         --  be above zero.  Merging them into waiting left both
         --  tests behind, and "count is zero or count is not zero"
         --  refuses every envelope there is.  The reason for
         --  waiting lives in the transition reason now, which is
         --  what the merge said it would.
         elsif Form = Dasyure_Spool_Envelope_Helpers.Acquired_Form
           and then Retries /= 0
         then
            return Invalid_Retry_Count;
         elsif UID /= ""
           and then not Dasyure_Spool_Helpers.Valid_V2_UID_Bytes (UID)
         then
            return Invalid_User_Reference;
         elsif Verified_Key_ID /= ""
           and then not Safe_Verified_Key_ID (Verified_Key_ID)
         then
            return Invalid_Auth_Context;
         end if;
      end;
      return Envelope_OK;
   end Envelope_Metadata_Status;

   function Lexical_Status
     (Status : Dasyure_JSON_Lexical_Boundary.Scan_Status)
      return Envelope_Status
   is
      use Dasyure_JSON_Lexical_Boundary;
   begin
      return
        (case Status is
           when Scan_OK                    => Envelope_OK,
           when Input_Too_Large            => Control_Too_Large,
           when Invalid_UTF8               => Invalid_UTF8,
           when Invalid_JSON               => Invalid_JSON,
           when Invalid_Root               => Invalid_Root,
           when Duplicate_Key              => Duplicate_JSON_Key,
           when Depth_Limit_Exceeded       => JSON_Depth_Exceeded,
           when Node_Limit_Exceeded        => JSON_Node_Exceeded,
           when Member_Limit_Exceeded      => JSON_Member_Exceeded,
           when Array_Limit_Exceeded       => JSON_Array_Exceeded,
           when Member_Name_Limit_Exceeded => JSON_Name_Exceeded,
           when String_Limit_Exceeded      => JSON_String_Exceeded,
           when Scan_Internal_Error        => Operational_Error);
   end Lexical_Status;

   procedure Set_Common
     (Root                  : in out Dasyure_JSON.Value;
      Form                  : Dasyure_Spool_Envelope_Helpers.Envelope_Form;
      Queue_ID              : String;
      Logical_ID            : String;
      Scope                 : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      Kind                  : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      UID                   : String;
      Source                : Dasyure_Spool_Envelope_Helpers.Envelope_Source;
      Verified_Key_ID       : String;
      Created_Us            : Dasyure_Spool_Helpers.V2_Timestamp;
      Due_Us                : Dasyure_Spool_Helpers.V2_Timestamp;
      Retry_Count           : Natural;
      Sanitization_Schema   : Natural;
      Sanitization_Attempts : Natural;
      Last_Result           : Dasyure_Sanitization_Helpers.Last_Result)
   is
   begin
      Root := With_Field (Root, "schema", Create (Interfaces.Integer_64'(2)));
      Root := With_Field (Root, "form", Create (Dasyure_Spool_Envelope_Helpers.Form_Name (Form)));
      Root := With_Field (Root, "queue_id", Create (Queue_ID));
      Root := With_Field (Root, "logical_id", Create (Logical_ID));
      Root := With_Field (Root, "scope", Create (Dasyure_Spool_Envelope_Helpers.Scope_Name (Scope)));
      Root := With_Field (Root, "kind", Create (Dasyure_Spool_Envelope_Helpers.Kind_Name (Kind)));
      Root := With_Field (Root, "uid", Create (UID));
      Root := With_Field (Root, "source", Create (Dasyure_Spool_Envelope_Helpers.Source_Name (Source)));
      Root := With_Field (Root, "verified_key_id", Create (Verified_Key_ID));
      Root := With_Field (Root, "created_us", Create (Interfaces.Integer_64 (Created_Us)));
      Root := With_Field (Root, "due_us", Create (Interfaces.Integer_64 (Due_Us)));
      Root := With_Field (Root, "retry_count", Create (Interfaces.Integer_64 (Retry_Count)));
      Root := With_Field (Root, "sanitization_schema", Create (Interfaces.Integer_64 (Sanitization_Schema)));
      Root := With_Field (Root, "sanitization_attempts", Create (Interfaces.Integer_64
        (Sanitization_Attempts)));
      Root := With_Field (Root, "last_result", Create (Dasyure_Sanitization_Helpers.Last_Result_Name
        (Last_Result)));
   end Set_Common;

   procedure Decode
     (Payload           : String;
      State             : Dasyure_Spool_Helpers.V2_Spool_State;
      Expected_Queue_ID : String;
      Envelope          : out Decoded_Envelope;
      Status            : out Envelope_Status)
   is
      Scan : constant Dasyure_JSON_Lexical_Boundary.Scan_Report :=
        Dasyure_JSON_Lexical_Boundary.Scan_Object
          (Payload, Dasyure_JSON_Lexical_Boundary.Spool_Control);
      Root : Dasyure_JSON.Value := Create_Null;
   begin
      Envelope := Empty_Envelope;
      if Scan.Status /= Dasyure_JSON_Lexical_Boundary.Scan_OK then
         Status := Lexical_Status (Scan.Status);
         return;
      end if;
      begin
         Root := Read (Payload);
      exception
         when Dasyure_JSON.Invalid_JSON =>
            Status := Invalid_JSON;
            return;
         when others =>
            Status := Operational_Error;
            return;
      end;

      if Dasyure_JSON.Kind (Root) /= Object_Value then
         Status := Invalid_Root;
         return;
      elsif not Is_String_Field (Root, "form") then
         Status := Wrong_Field_Type;
         return;
      end if;

      declare
         Parsed_Form : constant Dasyure_Spool_Envelope_Helpers.Envelope_Form :=
           Dasyure_Spool_Envelope_Helpers.Parse_Form
             (String_Field (Root, "form"));
         Acquired : constant Boolean :=
           Parsed_Form = Dasyure_Spool_Envelope_Helpers.Acquired_Form;
      begin
         if Parsed_Form = Dasyure_Spool_Envelope_Helpers.Unknown_Form then
            Status := Invalid_State_Envelope;
            return;
         elsif (Acquired
                and then not Object_Fields_Allowed
                  (Root, 17 + Optional_Error (Root), 1))
           or else
             (not Acquired
              and then not Object_Fields_Allowed
                (Root, 16 + Optional_Error (Root), 2))
         then
            Status := Invalid_Field_Set;
            return;
         end if;

         if not Is_Integer_Field (Root, "schema")
           or else not Is_String_Field (Root, "queue_id")
           or else not Is_String_Field (Root, "logical_id")
           or else not Is_String_Field (Root, "scope")
           or else not Is_String_Field (Root, "kind")
           or else not Is_String_Field (Root, "uid")
           or else not Is_String_Field (Root, "source")
           or else not Is_String_Field (Root, "verified_key_id")
           or else not Is_Integer_Field (Root, "created_us")
           or else not Is_Integer_Field (Root, "due_us")
           or else not Is_Integer_Field (Root, "retry_count")
           or else not Is_Integer_Field (Root, "sanitization_schema")
           or else not Is_Integer_Field (Root, "sanitization_attempts")
           or else not Is_String_Field (Root, "last_result")
           or else
             (Has_Field (Root, "last_error")
              and then
                (not Is_String_Field (Root, "last_error")
                 or else not Dasyure_Spool_Envelope_Helpers.Valid_Last_Error
                   (String_Field (Root, "last_error"))))
         then
            Status := Wrong_Field_Type;
            return;
         elsif Integer_64_Field (Root, "schema") /= 2 then
            Status := Invalid_Schema;
            return;
         end if;

         declare
            Physical : constant String := String_Field (Root, "queue_id");
            Semantic : constant String := String_Field (Root, "logical_id");
            Parsed_Scope : constant
              Dasyure_Spool_Envelope_Helpers.Queue_Scope :=
                Dasyure_Spool_Envelope_Helpers.Parse_Scope
                  (String_Field (Root, "scope"));
            Parsed_Kind : constant Dasyure_Spool_Envelope_Helpers.Job_Kind :=
              Dasyure_Spool_Envelope_Helpers.Parse_Kind
                (String_Field (Root, "kind"));
            Parsed_Source : constant
              Dasyure_Spool_Envelope_Helpers.Envelope_Source :=
                Dasyure_Spool_Envelope_Helpers.Parse_Source
                  (String_Field (Root, "source"));
            User_ID : constant String := String_Field (Root, "uid");
            Verified : constant String :=
              String_Field (Root, "verified_key_id");
            Created_Value : constant Interfaces.Integer_64 :=
              Integer_64_Field (Root, "created_us");
            Due_Value : constant Interfaces.Integer_64 :=
              Integer_64_Field (Root, "due_us");
            Retry_Value : constant Interfaces.Integer_64 :=
              Integer_64_Field (Root, "retry_count");
            Schema_Value : constant Interfaces.Integer_64 :=
              Integer_64_Field (Root, "sanitization_schema");
            Attempts_Value : constant Interfaces.Integer_64 :=
              Integer_64_Field (Root, "sanitization_attempts");
            Result_Name : constant String := String_Field (Root, "last_result");
         begin
            Status := Envelope_Metadata_Status
              (State                       => State,
               Form                        => Parsed_Form,
               Physical_ID                 => Physical,
               Expected_Queue_ID           => Expected_Queue_ID,
               Logical_ID                  => Semantic,
               Scope                       => Parsed_Scope,
               Kind                        => Parsed_Kind,
               UID                         => User_ID,
               Source                      => Parsed_Source,
               Verified_Key_ID             => Verified,
               Created_Value               => Created_Value,
               Due_Value                   => Due_Value,
               Retry_Value                 => Retry_Value,
               Sanitization_Schema_Value   => Schema_Value,
               Sanitization_Attempts_Value => Attempts_Value,
               Last_Result_Name            => Result_Name);
            if Status /= Envelope_OK then
               return;
            end if;

            declare
               Created : constant Dasyure_Spool_Helpers.V2_Timestamp :=
                 Dasyure_Spool_Helpers.V2_Timestamp (Created_Value);
               Due : constant Dasyure_Spool_Helpers.V2_Timestamp :=
                 Dasyure_Spool_Helpers.V2_Timestamp (Due_Value);
               Retries : constant Natural := Natural (Retry_Value);
               Attempts : constant Natural := Natural (Attempts_Value);
               Parsed_Result : constant Dasyure_Sanitization_Helpers.Last_Result :=
                 Dasyure_Sanitization_Helpers.Parse_Last_Result (Result_Name);
               Raw_Object : Dasyure_JSON.Value := Create_Null;
               Canonical : Dasyure_JSON.Value := Create_Null;
               Decoded_Body : Unbounded_String;
            begin
               if Acquired then
                  if Dasyure_JSON.Kind (Field (Root, "raw")) /= Object_Value
                    or else Dasyure_JSON.Kind (Field (Root, "data")) /= Null_Value
                  then
                     Status := Wrong_Field_Type;
                     return;
                  end if;
                  Raw_Object := Field (Root, "raw");
                  if not Object_Fields_Allowed (Raw_Object, 4, 3)
                    or else not Is_String_Field (Raw_Object, "content_type")
                    or else not Is_String_Field (Raw_Object, "body_base64")
                    or else not Is_String_Field (Raw_Object, "body_sha256")
                    or else not Has_Field (Raw_Object, "request")
                    or else Dasyure_JSON.Kind (Field (Raw_Object, "request")) /= Object_Value
                  then
                     Status := Invalid_Field_Set;
                     return;
                  elsif not Dasyure_HTTP_Out_Helpers
                    .Is_Activity_JSON_Content_Type
                      (String_Field (Raw_Object, "content_type"))
                    or else not Request_Valid
                      (Field (Raw_Object, "request"),
                       String_Field (Raw_Object, "content_type"))
                  then
                     Status := Invalid_Request;
                     return;
                  elsif not Valid_Base64
                    (String_Field (Raw_Object, "body_base64"), Decoded_Body)
                  then
                     Status := Invalid_Base64;
                     return;
                  elsif not Is_Lower_Hex_64
                    (String_Field (Raw_Object, "body_sha256"))
                    or else GNAT.SHA256.Digest (To_String (Decoded_Body)) /=
                      String_Field (Raw_Object, "body_sha256")
                  then
                     Status := Raw_Hash_Mismatch;
                     return;
                  end if;

                  declare
                     Body_Scan : constant
                       Dasyure_JSON_Lexical_Boundary.Scan_Report :=
                         Dasyure_JSON_Lexical_Boundary.Scan_Object
                           (To_String (Decoded_Body),
                            Dasyure_JSON_Lexical_Boundary
                              .ActivityPub_Document);
                  begin
                     if Body_Scan.Status /=
                       Dasyure_JSON_Lexical_Boundary.Scan_OK
                     then
                        Status := Lexical_Status (Body_Scan.Status);
                        return;
                     end if;
                  end;
               else
                  if Dasyure_JSON.Kind (Field (Root, "data")) /= Object_Value then
                     Status := Wrong_Field_Type;
                     return;
                  end if;
                  Canonical := Field (Root, "data");
                  Status := Job_Data_Status
                    (Canonical, Parsed_Kind, Parsed_Scope, User_ID);
                  if Status /= Envelope_OK then
                     return;
                  end if;
               end if;

               Envelope :=
                 (Valid              => True,
                  Envelope_Form      => Parsed_Form,
                  Envelope_Source    => Parsed_Source,
                  Queue_Scope        => Parsed_Scope,
                  Job_Kind           => Parsed_Kind,
                  Physical_ID        => To_Unbounded_String (Physical),
                  Semantic_ID        => To_Unbounded_String (Semantic),
                  User_ID            => To_Unbounded_String (User_ID),
                  Verified_Key       => To_Unbounded_String (Verified),
                  Created            => Created,
                  Due                => Due,
                  Retries            => Retries,
                  Sanitization_Tries => Attempts,
                  Result             => Parsed_Result,
                  Error_Text         =>
                    (if Has_Field (Root, "last_error")
                     then To_Unbounded_String
                       (String_Field (Root, "last_error"))
                     else Null_Unbounded_String),
                  Raw_Content_Type   =>
                    (if Acquired then
                       To_Unbounded_String
                         (String_Field (Raw_Object, "content_type"))
                     else Null_Unbounded_String),
                  Raw_Bytes          => Decoded_Body,
                  Request_Projection =>
                    (if Acquired then Field (Raw_Object, "request") else Create_Null),
                  Canonical_Data     => Canonical);
               Status := Envelope_OK;
            end;
         end;
      end;
   exception
      when others =>
         Envelope := Empty_Envelope;
         Status := Operational_Error;
   end Decode;

   procedure Encode_Acquired
     (State                 : Dasyure_Spool_Helpers.V2_Spool_State;
      Queue_ID              : String;
      Logical_ID            : String;
      Scope                 : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      UID                   : String;
      Source                : Dasyure_Spool_Envelope_Helpers.Envelope_Source;
      Verified_Key_ID       : String;
      Created_Us            : Dasyure_Spool_Helpers.V2_Timestamp;
      Due_Us                : Dasyure_Spool_Helpers.V2_Timestamp;
      Sanitization_Attempts : Natural;
      Last_Result           : Dasyure_Sanitization_Helpers.Last_Result;
      Content_Type          : String;
      Raw_Body              : String;
      Request               : Dasyure_JSON.Value;
      Payload               : out Unbounded_String;
      Status                : out Envelope_Status)
   is
      Root : Dasyure_JSON.Value := Create_Object;
      Raw  : Dasyure_JSON.Value := Create_Object;
      Candidate : Unbounded_String;
   begin
      Payload := Null_Unbounded_String;
      if Raw_Body'Length = 0 then
         Status := Invalid_Activity;
         return;
      elsif Raw_Body'Length >
          Dasyure_Sanitization_Helpers.Max_ActivityPub_Raw_Body_Bytes
      then
         Status := Control_Too_Large;
         return;
      elsif not Request_Valid (Request, Content_Type) then
         Status := Invalid_Request;
         return;
      end if;

      Set_Common
        (Root, Dasyure_Spool_Envelope_Helpers.Acquired_Form, Queue_ID,
         Logical_ID, Scope, Dasyure_Spool_Envelope_Helpers.Input_Job, UID,
         Source, Verified_Key_ID, Created_Us, Due_Us, 0, 0,
         Sanitization_Attempts, Last_Result);
      Raw := With_Field (Raw, "content_type", Create (Content_Type));
      Raw := With_Field (Raw, "body_base64", Create (Dasyure_Base64.Encode (Raw_Body)));
      Raw := With_Field (Raw, "body_sha256", Create (GNAT.SHA256.Digest (Raw_Body)));
      Raw := With_Field (Raw, "request", Request);
      Root := With_Field (Root, "raw", Raw);
      Root := With_Field (Root, "data", Create_Null);
      Candidate := To_Unbounded_String (Write (Root));
      if Length (Candidate) >
        Dasyure_Sanitization_Helpers.Max_Durable_Control_Bytes
      then
         Status := Control_Too_Large;
         return;
      end if;
      declare
         Candidate_Scan : constant
           Dasyure_JSON_Lexical_Boundary.Scan_Report :=
             Dasyure_JSON_Lexical_Boundary.Scan_Object
               (To_String (Candidate),
                Dasyure_JSON_Lexical_Boundary.Spool_Control);
      begin
         if Candidate_Scan.Status /=
           Dasyure_JSON_Lexical_Boundary.Scan_OK
         then
            Status := Lexical_Status (Candidate_Scan.Status);
            return;
         end if;
      end;
      Status := Envelope_Metadata_Status
        (State                       => State,
         Form                        =>
           Dasyure_Spool_Envelope_Helpers.Acquired_Form,
         Physical_ID                 => Queue_ID,
         Expected_Queue_ID           => Queue_ID,
         Logical_ID                  => Logical_ID,
         Scope                       => Scope,
         Kind                        =>
           Dasyure_Spool_Envelope_Helpers.Input_Job,
         UID                         => UID,
         Source                      => Source,
         Verified_Key_ID             => Verified_Key_ID,
         Created_Value               => Interfaces.Integer_64 (Created_Us),
         Due_Value                   => Interfaces.Integer_64 (Due_Us),
         Retry_Value                 => 0,
         Sanitization_Schema_Value   => 0,
         Sanitization_Attempts_Value =>
           Interfaces.Integer_64 (Sanitization_Attempts),
         Last_Result_Name            =>
           Dasyure_Sanitization_Helpers.Last_Result_Name (Last_Result));
      if Status /= Envelope_OK then
         return;
      end if;
      declare
         Body_Scan : constant
           Dasyure_JSON_Lexical_Boundary.Scan_Report :=
             Dasyure_JSON_Lexical_Boundary.Scan_Object
               (Raw_Body,
                Dasyure_JSON_Lexical_Boundary.ActivityPub_Document);
      begin
         if Body_Scan.Status /=
           Dasyure_JSON_Lexical_Boundary.Scan_OK
         then
            Status := Lexical_Status (Body_Scan.Status);
            return;
         end if;
      end;
      Payload := Candidate;
   exception
      when others =>
         Payload := Null_Unbounded_String;
         Status := Operational_Error;
   end Encode_Acquired;

   procedure Encode_Canonical
     (State                 : Dasyure_Spool_Helpers.V2_Spool_State;
      Queue_ID              : String;
      Logical_ID            : String;
      Scope                 : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      Kind                  : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      UID                   : String;
      Source                : Dasyure_Spool_Envelope_Helpers.Envelope_Source;
      Verified_Key_ID       : String;
      Created_Us            : Dasyure_Spool_Helpers.V2_Timestamp;
      Due_Us                : Dasyure_Spool_Helpers.V2_Timestamp;
      Retry_Count           : Natural;
      Sanitization_Attempts : Natural;
      Last_Result           : Dasyure_Sanitization_Helpers.Last_Result;
      Data                  : Dasyure_JSON.Value;
      Payload               : out Unbounded_String;
      Status                : out Envelope_Status;
      Last_Error            : String := "")
   is
      Root : Dasyure_JSON.Value := Create_Object;
      Candidate : Unbounded_String;
   begin
      Payload := Null_Unbounded_String;
      Status := Job_Data_Status (Data, Kind, Scope, UID);
      if Status /= Envelope_OK then
         return;
      end if;
      Set_Common
        (Root, Dasyure_Spool_Envelope_Helpers.Canonical_Form, Queue_ID,
         Logical_ID, Scope, Kind, UID, Source, Verified_Key_ID, Created_Us,
         Due_Us, Retry_Count,
         Dasyure_Spool_Envelope_Helpers.Current_Sanitization_Schema,
         Sanitization_Attempts, Last_Result);
      if Dasyure_Spool_Envelope_Helpers.Valid_Last_Error (Last_Error) then
         Root := With_Field (Root, "last_error", Create (Last_Error));
      end if;
      Root := With_Field (Root, "data", Data);
      Candidate := To_Unbounded_String (Write (Root));
      if Length (Candidate) >
        Dasyure_Sanitization_Helpers.Max_Durable_Control_Bytes
      then
         Status := Control_Too_Large;
         return;
      end if;
      declare
         Candidate_Scan : constant
           Dasyure_JSON_Lexical_Boundary.Scan_Report :=
             Dasyure_JSON_Lexical_Boundary.Scan_Object
               (To_String (Candidate),
                Dasyure_JSON_Lexical_Boundary.Spool_Control);
      begin
         if Candidate_Scan.Status /=
           Dasyure_JSON_Lexical_Boundary.Scan_OK
         then
            Status := Lexical_Status (Candidate_Scan.Status);
            return;
         end if;
      end;
      Status := Envelope_Metadata_Status
        (State                       => State,
         Form                        =>
           Dasyure_Spool_Envelope_Helpers.Canonical_Form,
         Physical_ID                 => Queue_ID,
         Expected_Queue_ID           => Queue_ID,
         Logical_ID                  => Logical_ID,
         Scope                       => Scope,
         Kind                        => Kind,
         UID                         => UID,
         Source                      => Source,
         Verified_Key_ID             => Verified_Key_ID,
         Created_Value               => Interfaces.Integer_64 (Created_Us),
         Due_Value                   => Interfaces.Integer_64 (Due_Us),
         Retry_Value                 => Interfaces.Integer_64 (Retry_Count),
         Sanitization_Schema_Value   =>
           Interfaces.Integer_64
             (Dasyure_Spool_Envelope_Helpers.Current_Sanitization_Schema),
         Sanitization_Attempts_Value =>
           Interfaces.Integer_64 (Sanitization_Attempts),
         Last_Result_Name            =>
           Dasyure_Sanitization_Helpers.Last_Result_Name (Last_Result));
      if Status /= Envelope_OK then
         return;
      end if;
      Payload := Candidate;
   exception
      when others =>
         Payload := Null_Unbounded_String;
         Status := Operational_Error;
   end Encode_Canonical;

   function Is_Valid (Envelope : Decoded_Envelope) return Boolean is
     (Envelope.Valid);

   function Form
     (Envelope : Decoded_Envelope)
      return Dasyure_Spool_Envelope_Helpers.Envelope_Form
   is (Envelope.Envelope_Form);

   function Source
     (Envelope : Decoded_Envelope)
      return Dasyure_Spool_Envelope_Helpers.Envelope_Source
   is (Envelope.Envelope_Source);

   function Scope
     (Envelope : Decoded_Envelope)
      return Dasyure_Spool_Envelope_Helpers.Queue_Scope
   is (Envelope.Queue_Scope);

   function Kind
     (Envelope : Decoded_Envelope)
      return Dasyure_Spool_Envelope_Helpers.Job_Kind
   is (Envelope.Job_Kind);

   function Queue_ID (Envelope : Decoded_Envelope) return String is
     (To_String (Envelope.Physical_ID));

   function Logical_ID (Envelope : Decoded_Envelope) return String is
     (To_String (Envelope.Semantic_ID));

   function UID (Envelope : Decoded_Envelope) return String is
     (To_String (Envelope.User_ID));

   function Verified_Key_ID (Envelope : Decoded_Envelope) return String is
     (To_String (Envelope.Verified_Key));

   function Created_Us
     (Envelope : Decoded_Envelope)
      return Dasyure_Spool_Helpers.V2_Timestamp
   is (Envelope.Created);

   function Due_Us
     (Envelope : Decoded_Envelope)
      return Dasyure_Spool_Helpers.V2_Timestamp
   is (Envelope.Due);

   function Retry_Count (Envelope : Decoded_Envelope) return Natural is
     (Envelope.Retries);

   function Sanitization_Attempts
     (Envelope : Decoded_Envelope) return Natural
   is (Envelope.Sanitization_Tries);

   function Last_Result
     (Envelope : Decoded_Envelope)
      return Dasyure_Sanitization_Helpers.Last_Result
   is (Envelope.Result);

   function Last_Error (Envelope : Decoded_Envelope) return String is
     (To_String (Envelope.Error_Text));

   function Content_Type (Envelope : Decoded_Envelope) return String is
     (To_String (Envelope.Raw_Content_Type));

   function Raw_Body (Envelope : Decoded_Envelope) return String is
     (To_String (Envelope.Raw_Bytes));

   function Request
     (Envelope : Decoded_Envelope) return Dasyure_JSON.Value
   is (Envelope.Request_Projection);

   function Data
     (Envelope : Decoded_Envelope) return Dasyure_JSON.Value
   is (Envelope.Canonical_Data);

   function Lane_Of_Destination
     (URL_Or_Host : String) return Dasyure_Spool_Helpers.V2_Lane
   is
   begin
      if URL_Or_Host'Length = 0
        or else URL_Or_Host'Length > Dasyure_URL_Helpers.Max_URL_Length
      then
         return Dasyure_Spool_Helpers.V2_Lane_Of_Host (URL_Or_Host);
      end if;
      declare
         Copy : constant String (1 .. URL_Or_Host'Length) := URL_Or_Host;
         Authority : constant String :=
           (if Ada.Strings.Fixed.Index (Copy, "://") = 0 then Copy
            else Dasyure_URL_Helpers.Hostname_From_URL (Copy));
      begin
         return Dasyure_Spool_Helpers.V2_Lane_Of_Host
           (Dasyure_URL_Helpers.Normalize_Host (Authority));
      end;
   end Lane_Of_Destination;

   function Host_Of_Last_Error (Text : String) return String is
      Space : constant Natural :=
        Ada.Strings.Fixed.Index (Text, " ", Ada.Strings.Backward);
   begin
      return (if Space = 0 then "" else Text (Space + 1 .. Text'Last));
   end Host_Of_Last_Error;

   function Destination_Lane
     (Envelope : Decoded_Envelope) return Dasyure_Spool_Helpers.V2_Lane
   is
      Fields : constant Dasyure_JSON.Value := Envelope.Canonical_Data;
   begin
      if Envelope.Job_Kind = Dasyure_Spool_Envelope_Helpers.Output_Job
        and then Dasyure_JSON.Kind (Fields) = Object_Value
        and then Has_Field (Fields, "inbox")
        and then Dasyure_JSON.Kind (Field (Fields, "inbox")) =
          String_Value
      then
         --  An audience control goes through its door, and door k is
         --  lanes 2k and 2k+1: it names the first.
         if Is_Audience (Envelope) and then Has_Field (Fields, "door")
           and then Dasyure_JSON.Kind (Field (Fields, "door")) =
             Integer_Value
           and then Integer_64_Field (Fields, "door") in 0 .. 3
         then
            return Dasyure_Spool_Helpers.V2_Lane
              (2 * Integer_64_Field (Fields, "door"));
         end if;
         return Lane_Of_Destination (Get (Field (Fields, "inbox")));
      end if;
      return Lane_Of_Destination
        (Host_Of_Last_Error (To_String (Envelope.Error_Text)));
   end Destination_Lane;

   function Is_Audience (Envelope : Decoded_Envelope) return Boolean is
      Fields : constant Dasyure_JSON.Value := Envelope.Canonical_Data;
   begin
      return Envelope.Job_Kind = Dasyure_Spool_Envelope_Helpers.Output_Job
        and then Dasyure_JSON.Kind (Fields) = Object_Value
        and then Has_Field (Fields, "audience")
        and then Dasyure_JSON.Kind (Field (Fields, "audience")) =
          Boolean_Value
        and then Dasyure_JSON.Get (Field (Fields, "audience"));
   end Is_Audience;
end Dasyure_Spool_Envelope.V2;
