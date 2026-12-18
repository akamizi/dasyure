package body Dasyure_Spool_Envelope_Helpers
  with SPARK_Mode
is
   function Parse_Kind (Name : String) return Job_Kind is
   begin
      if Name = "input" then
         return Input_Job;
      elsif Name = "output" then
         return Output_Job;
      elsif Name = "message" then
         return Message_Job;
      elsif Name = "actor_refresh" then
         return Actor_Refresh_Job;
      elsif Name = "object_request" then
         return Object_Request_Job;
      elsif Name = "verify_links" then
         return Verify_Links_Job;
      elsif Name = "notify_webhook" then
         return Notify_Webhook_Job;
      elsif Name = "collect_outbox" then
         return Collect_Outbox_Job;
      elsif Name = "collect_replies" then
         return Collect_Replies_Job;
      elsif Name = "close_question" then
         return Close_Question_Job;
      elsif Name = "scheduled" then
         return Scheduled_Job;
      elsif Name = "webmention" then
         return Webmention_Job;
      elsif Name = "rss_hashtag_poll" then
         return RSS_Hashtag_Poll_Job;
      elsif Name = "instance_policy_probe" then
         return Instance_Policy_Probe_Job;
      elsif Name = "purge" then
         return Purge_Job;
      elsif Name = "fsck" then
         return Fsck_Job;
      elsif Name = "email" then
         return Email_Job;
      elsif Name = "ntfy" then
         return Ntfy_Job;
      elsif Name = "local_delivery" then
         return Local_Delivery_Job;
      elsif Name = "account_import" then
         return Account_Import_Job;
      elsif Name = "local_action" then
         return Local_Action_Job;
      else
         return Unknown_Job;
      end if;
   end Parse_Kind;

   function Kind_Name (Kind : Job_Kind) return String is
   begin
      case Kind is
         when Unknown_Job          => return "";
         when Input_Job            => return "input";
         when Output_Job           => return "output";
         when Message_Job          => return "message";
         when Actor_Refresh_Job    => return "actor_refresh";
         when Object_Request_Job   => return "object_request";
         when Verify_Links_Job     => return "verify_links";
         when Notify_Webhook_Job   => return "notify_webhook";
         when Collect_Outbox_Job   => return "collect_outbox";
         when Collect_Replies_Job  => return "collect_replies";
         when Close_Question_Job   => return "close_question";
         when Scheduled_Job        => return "scheduled";
         when Webmention_Job       => return "webmention";
         when RSS_Hashtag_Poll_Job => return "rss_hashtag_poll";
         when Instance_Policy_Probe_Job => return "instance_policy_probe";
         when Purge_Job            => return "purge";
         when Fsck_Job             => return "fsck";
         when Email_Job            => return "email";
         when Ntfy_Job             => return "ntfy";
         when Local_Delivery_Job   => return "local_delivery";
         when Account_Import_Job   => return "account_import";
         when Local_Action_Job     => return "local_action";
      end case;
   end Kind_Name;

   function Parse_Scope (Name : String) return Queue_Scope is
   begin
      if Name = "global" then
         return Global_Scope;
      elsif Name = "user" then
         return User_Scope;
      else
         return Unknown_Scope;
      end if;
   end Parse_Scope;

   function Scope_Name (Scope : Queue_Scope) return String is
   begin
      case Scope is
         when Unknown_Scope => return "";
         when Global_Scope  => return "global";
         when User_Scope    => return "user";
      end case;
   end Scope_Name;

   function Scope_Allows_Kind
     (Scope : Queue_Scope;
      Kind  : Job_Kind) return Boolean
   is
   begin
      return
        (Scope = Global_Scope
         and then
           Kind in Input_Job
                 | Output_Job
                 | Webmention_Job
                 | RSS_Hashtag_Poll_Job
                 | Instance_Policy_Probe_Job
                 | Purge_Job
                 | Fsck_Job
                 | Email_Job
                 | Ntfy_Job
                 | Local_Delivery_Job
                 | Local_Action_Job)
        or else
          (Scope = User_Scope
           and then
             Kind in Input_Job
                   | Message_Job
                   | Actor_Refresh_Job
                   | Object_Request_Job
                   | Verify_Links_Job
                   | Notify_Webhook_Job
                   | Collect_Outbox_Job
                   | Collect_Replies_Job
                   | Close_Question_Job
                   | Scheduled_Job
                   | Local_Delivery_Job
                   | Account_Import_Job
                   | Local_Action_Job);
   end Scope_Allows_Kind;

   function Requires_User_Reference
     (Kind  : Job_Kind;
      Scope : Queue_Scope) return Boolean
   is
   begin
      return Scope = User_Scope or else Kind in Output_Job | Ntfy_Job;
   end Requires_User_Reference;

   function Is_Forbidden_Top_Level_Field
     (Kind : Job_Kind;
      Name : String) return Boolean
   is
   begin
      return Name = "ntid"
        or else Name = "retries"
        or else (Kind = Output_Job and then Name = "seckey")
        or else
          (Kind = Ntfy_Job
           and then (Name = "ntfy_server" or else Name = "ntfy_token"));
   end Is_Forbidden_Top_Level_Field;

   function Is_Allowed_Request_Field (Name : String) return Boolean is
   begin
      return Name = "method"
        or else Name = "uri"
        or else Name = "path"
        or else Name = "host"
        or else Name = "date"
        or else Name = "digest"
        or else Name = "content-type"
        or else Name = "accept";
   end Is_Allowed_Request_Field;

   function Is_Forbidden_Request_Field (Name : String) return Boolean is
   begin
      return not Is_Allowed_Request_Field (Name);
   end Is_Forbidden_Request_Field;

   function Valid_Port (Value : String) return Boolean
     with Global => null;

   function Valid_Port (Value : String) return Boolean is
      Number : Natural := 0;
      Digit  : Natural;
   begin
      if Value'Length = 0 or else Value'Length > 5 then
         return False;
      end if;

      for Index in Value'Range loop
         if Value (Index) not in '0' .. '9' then
            return False;
         end if;
         Digit := Character'Pos (Value (Index)) - Character'Pos ('0');
         if Number > (65_535 - Digit) / 10 then
            return False;
         end if;
         Number := Number * 10 + Digit;
         pragma Loop_Invariant (Number <= 65_535);
      end loop;
      return Number > 0;
   end Valid_Port;

   function Valid_Request_Host (Value : String) return Boolean is
      V                 : constant String (1 .. Value'Length) := Value;
      Colon_Count       : Natural := 0;
      Close             : Natural := 0;
      Port_Separator    : Natural := 0;
      Label_Length      : Natural := 0;
      At_Label_Start    : Boolean := True;
      Previous_Hyphen   : Boolean := False;
   begin
      if V'Length not in 1 .. 253 then
         return False;
      end if;

      if V (1) = '[' then
         for Index in 2 .. V'Last loop
            if V (Index) = ']' then
               if Close /= 0 then
                  return False;
               end if;
               Close := Index;
            elsif Close = 0 then
               if V (Index) = ':' then
                  if Colon_Count = 253 then
                     return False;
                  end if;
                  Colon_Count := Colon_Count + 1;
               elsif V (Index) not in '0' .. '9'
                 and then V (Index) not in 'a' .. 'f'
                 and then V (Index) not in 'A' .. 'F'
                 and then V (Index) /= '.'
               then
                  return False;
               end if;
            end if;
            pragma Loop_Invariant (Colon_Count <= 253);
            pragma Loop_Invariant (Close = 0 or else Close in 2 .. Index);
         end loop;
         if Close <= 2 or else Colon_Count < 2 then
            return False;
         elsif Close = V'Last then
            return True;
         elsif Close >= V'Last - 1 or else V (Close + 1) /= ':' then
            return False;
         else
            return Valid_Port (V (Close + 2 .. V'Last));
         end if;
      end if;

      for Index in V'Range loop
         if V (Index) = ':' then
            if Port_Separator /= 0 then
               return False;
            end if;
            Port_Separator := Index;
         end if;
         pragma Loop_Invariant
           (Port_Separator = 0 or else Port_Separator in 1 .. Index);
      end loop;

      declare
         Host_Last : constant Natural :=
           (if Port_Separator = 0 then V'Last else Port_Separator - 1);
      begin
         if Host_Last < 1
           or else (Port_Separator /= 0
                    and then
                      (Port_Separator = V'Last
                       or else not Valid_Port
                         (V (Port_Separator + 1 .. V'Last))))
         then
            return False;
         end if;

         for Index in 1 .. Host_Last loop
            if V (Index) = '.' then
               if At_Label_Start or else Previous_Hyphen then
                  return False;
               end if;
               Label_Length := 0;
               At_Label_Start := True;
               Previous_Hyphen := False;
            elsif V (Index) in 'a' .. 'z'
              or else V (Index) in 'A' .. 'Z'
              or else V (Index) in '0' .. '9'
              or else V (Index) = '-'
            then
               if At_Label_Start and then V (Index) = '-' then
                  return False;
               elsif Label_Length = 63 then
                  return False;
               end if;
               Label_Length := Label_Length + 1;
               At_Label_Start := False;
               Previous_Hyphen := V (Index) = '-';
            else
               return False;
            end if;
            pragma Loop_Invariant (Label_Length <= 63);
         end loop;
         return not At_Label_Start and then not Previous_Hyphen;
      end;
   end Valid_Request_Host;

   function Valid_Request_Target
     (Value       : String;
      Allow_Query : Boolean) return Boolean
   is
   begin
      if Value'Length not in 1 .. 4_096
        or else Value (Value'First) /= '/'
      then
         return False;
      end if;

      for Character_Of_Value of Value loop
         if Character_Of_Value <= ASCII.US
           or else Character_Of_Value = ASCII.DEL
           or else Character_Of_Value = ' '
           or else Character_Of_Value = '#'
           or else Character_Of_Value = '\'
           or else (not Allow_Query and then Character_Of_Value = '?')
         then
            return False;
         end if;
      end loop;
      return True;
   end Valid_Request_Target;

   function Request_Path_Matches_URI
     (URI  : String;
      Path : String) return Boolean
   is
      Query : Natural := 0;
   begin
      if not Valid_Request_Target (URI, Allow_Query => True)
        or else not Valid_Request_Target (Path, Allow_Query => False)
      then
         return False;
      end if;

      for Index in URI'Range loop
         if URI (Index) = '?' then
            Query := Index;
            exit;
         end if;
      end loop;
      if Query = 0 then
         return URI = Path;
      elsif Query = URI'First then
         return False;
      else
         return URI (URI'First .. Query - 1) = Path;
      end if;
   end Request_Path_Matches_URI;

   function Looks_Like_Legacy_IPv4_Literal
     (Value : String) return Boolean
   is
      V           : constant String (1 .. Value'Length) := Value;
      Label_Start : Positive := 1;

      function Numeric_Label (First, Last : Positive) return Boolean
        with
          Pre =>
            V'Length > 0
            and then First <= V'Last
            and then Last <= V'Last
            and then First <= Last;

      function Numeric_Label (First, Last : Positive) return Boolean is
         Hexadecimal : Boolean := False;
         Start       : Positive := First;
      begin
         if Last - First >= 2
           and then V (First) = '0'
           and then V (First + 1) in 'x' | 'X'
         then
            Hexadecimal := True;
            Start := First + 2;
         end if;
         if Start > Last then
            return False;
         end if;
         for Index in Start .. Last loop
            if V (Index) not in '0' .. '9'
              and then
                (not Hexadecimal
                 or else V (Index) not in 'a' .. 'f' | 'A' .. 'F')
            then
               return False;
            end if;
         end loop;
         return True;
      end Numeric_Label;
   begin
      if V'Length = 0 then
         return False;
      end if;
      for Index in V'Range loop
         if V (Index) = '.' then
            if Index = Label_Start
              or else Index = V'Last
              or else not Numeric_Label (Label_Start, Index - 1)
            then
               return False;
            end if;
            Label_Start := Index + 1;
         end if;
         pragma Loop_Invariant (Label_Start in V'Range);
         pragma Loop_Invariant (Label_Start <= Index + 1);
      end loop;
      return Numeric_Label (Label_Start, V'Last);
   end Looks_Like_Legacy_IPv4_Literal;

   function Envelope_Input_Valid
     (Scope           : Queue_Scope;
      Kind            : Job_Kind;
      UID_Length      : Natural;
      Verified_Length : Natural) return Boolean
   is
   begin
      return Scope_Allows_Kind (Scope, Kind)
        and then
          (if Requires_User_Reference (Kind, Scope) then
             UID_Length > 0
           else
             UID_Length = 0)
        and then (Kind /= Input_Job or else Verified_Length > 0);
   end Envelope_Input_Valid;

   function Parse_Form (Name : String) return Envelope_Form is
   begin
      if Name = "acquired" then
         return Acquired_Form;
      elsif Name = "canonical" then
         return Canonical_Form;
      else
         return Unknown_Form;
      end if;
   end Parse_Form;

   function Form_Name (Form : Envelope_Form) return String is
   begin
      case Form is
         when Unknown_Form   => return "";
         when Acquired_Form  => return "acquired";
         when Canonical_Form => return "canonical";
      end case;
   end Form_Name;

   function Parse_Source (Name : String) return Envelope_Source is
   begin
      if Name = "activitypub_http" then
         return ActivityPub_HTTP_Source;
      elsif Name = "legacy_verified_input" then
         return Legacy_Verified_Input_Source;
      elsif Name = "activitypub_derived" then
         return ActivityPub_Derived_Source;
      elsif Name = "legacy_import" then
         return Legacy_Import_Source;
      elsif Name = "internal" then
         return Internal_Source;
      else
         return Unknown_Source;
      end if;
   end Parse_Source;

   function Source_Name (Source : Envelope_Source) return String is
   begin
      case Source is
         when Unknown_Source               => return "";
         when ActivityPub_HTTP_Source      => return "activitypub_http";
         when Legacy_Verified_Input_Source => return "legacy_verified_input";
         when ActivityPub_Derived_Source   => return "activitypub_derived";
         when Legacy_Import_Source         => return "legacy_import";
         when Internal_Source              => return "internal";
      end case;
   end Source_Name;

   function V2_State_Allows_Form
     (State : Dasyure_Spool_Helpers.V2_Spool_State;
      Form  : Envelope_Form) return Boolean
   is
      use Dasyure_Spool_Helpers;
   begin
      case Form is
         when Unknown_Form =>
            return False;
         when Acquired_Form =>
            --  Raw, not yet cleaned.  It waits in validation now,
            --  because the blocks are checked before anything is done
            --  to the payload; ingress is where it is cleaned, and tmp
            --  is where it lands.  A peer held back waits in tarpit,
            --  raw, until it is let into ingress.
            return State in V2_Tmp | V2_Validation | V2_Ingress
                            | V2_Tarpit | V2_Terminal;
         when Canonical_Form =>
            --  Everywhere a canonical control can be: staging while it
            --  is being written, every state past sanitization, and
            --  the end.  Said by subtraction, because the list version
            --  of this was already wrong about the four states added
            --  to the table and would be wrong again about the next.
            return State not in V2_Ingress;
      end case;
   end V2_State_Allows_Form;

   function V2_Source_Allows_Form
     (Source : Envelope_Source;
      Form   : Envelope_Form) return Boolean
   is
   begin
      return
        (Form = Acquired_Form
         and then
           Source in ActivityPub_HTTP_Source | Legacy_Verified_Input_Source)
        or else
          (Form = Canonical_Form
           and then
             Source in ActivityPub_HTTP_Source | ActivityPub_Derived_Source
                       | Legacy_Import_Source | Internal_Source);
   end V2_Source_Allows_Form;

   function V2_Source_Allows_Kind
     (Source : Envelope_Source;
      Kind   : Job_Kind) return Boolean
   is
   begin
      case Source is
         when Unknown_Source =>
            return False;
         when ActivityPub_HTTP_Source | Legacy_Verified_Input_Source =>
            return Kind = Input_Job;
         when ActivityPub_Derived_Source =>
            return Kind in Input_Job | Message_Job;
         when Legacy_Import_Source =>
            return Kind not in Unknown_Job | Local_Delivery_Job
              | Local_Action_Job;
         when Internal_Source =>
            return Kind /= Unknown_Job;
      end case;
   end V2_Source_Allows_Kind;

   function V2_Authentication_Context_Valid
     (Source              : Envelope_Source;
      Verified_Key_Length : Natural) return Boolean
   is
   begin
      case Source is
         when ActivityPub_HTTP_Source | Legacy_Verified_Input_Source
            | ActivityPub_Derived_Source =>
            return Verified_Key_Length in 1 .. 4_096;
         when Internal_Source =>
            return Verified_Key_Length = 0;
         when Legacy_Import_Source =>
            return Verified_Key_Length <= 4_096;
         when Unknown_Source =>
            return False;
      end case;
   end V2_Authentication_Context_Valid;

   function Is_Allowed_V2_Top_Level_Field
     (Name : String) return Boolean
   is
   begin
      return Name = "schema"
        or else Name = "form"
        or else Name = "queue_id"
        or else Name = "logical_id"
        or else Name = "scope"
        or else Name = "kind"
        or else Name = "uid"
        or else Name = "source"
        or else Name = "verified_key_id"
        or else Name = "created_us"
        or else Name = "due_us"
        or else Name = "retry_count"
        or else Name = "sanitization_schema"
        or else Name = "sanitization_attempts"
        or else Name = "last_result"
        or else Name = "last_error"
        or else Name = "raw"
        or else Name = "data";
   end Is_Allowed_V2_Top_Level_Field;

   function Is_Forbidden_V2_Top_Level_Field
     (Name : String) return Boolean
   is
   begin
      return not Is_Allowed_V2_Top_Level_Field (Name);
   end Is_Forbidden_V2_Top_Level_Field;

   function V2_Envelope_Valid
     (State                 : Dasyure_Spool_Helpers.V2_Spool_State;
      Form                  : Envelope_Form;
      Source                : Envelope_Source;
      Scope                 : Queue_Scope;
      Kind                  : Job_Kind;
      UID_Length            : Natural;
      Verified_Key_Length   : Natural;
      Logical_ID            : String;
      Sanitization_Schema   : Natural;
      Sanitization_Attempts : Natural;
      Has_Raw               : Boolean;
      Has_Data              : Boolean) return Boolean
   is
      Form_Shape_Valid : constant Boolean :=
        (Form = Acquired_Form and then Has_Raw and then not Has_Data)
        or else
          (Form = Canonical_Form and then Has_Data and then not Has_Raw);
      Sanitization_Valid : constant Boolean :=
        (Form = Acquired_Form
         and then Sanitization_Schema = 0
         and then Sanitization_Attempts <= Max_Sanitization_Attempts)
        or else
          (Form = Canonical_Form
           and then Sanitization_Schema = Current_Sanitization_Schema
           and then
             ((Source = ActivityPub_HTTP_Source
               and then
                 Sanitization_Attempts in 1 .. Max_Sanitization_Attempts)
              or else
                (Source = Legacy_Import_Source
                 and then
                   Sanitization_Attempts <= Max_Sanitization_Attempts)
              or else
                (Source in ActivityPub_Derived_Source | Internal_Source
                 and then Sanitization_Attempts = 0)));
   begin
      return V2_State_Allows_Form (State, Form)
        and then V2_Source_Allows_Form (Source, Form)
        and then V2_Source_Allows_Kind (Source, Kind)
        and then Scope_Allows_Kind (Scope, Kind)
        and then
          (if Requires_User_Reference (Kind, Scope) then
             UID_Length in 1 .. 128
           else
             UID_Length = 0)
        and then V2_Authentication_Context_Valid
          (Source, Verified_Key_Length)
        and then Dasyure_Spool_Helpers.Valid_V2_Logical_ID (Logical_ID)
        and then Form_Shape_Valid
        and then Sanitization_Valid;
   end V2_Envelope_Valid;
end Dasyure_Spool_Envelope_Helpers;
