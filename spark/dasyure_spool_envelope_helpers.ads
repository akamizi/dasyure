with Dasyure_Spool_Helpers;

package Dasyure_Spool_Envelope_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Job_Kind is
     (Unknown_Job,
      Input_Job,
      Output_Job,
      Message_Job,
      Actor_Refresh_Job,
      Object_Request_Job,
      Verify_Links_Job,
      Notify_Webhook_Job,
      Collect_Outbox_Job,
      Collect_Replies_Job,
      Close_Question_Job,
      Scheduled_Job,
      Webmention_Job,
      RSS_Hashtag_Poll_Job,
      Instance_Policy_Probe_Job,
      Purge_Job,
      Fsck_Job,
      Email_Job,
      Ntfy_Job,
      Local_Delivery_Job,
      Account_Import_Job,
      Local_Action_Job);

   type Queue_Scope is
     (Unknown_Scope,
      Global_Scope,
      User_Scope);

   type Envelope_Form is
     (Unknown_Form,
      Acquired_Form,
      Canonical_Form);

   type Envelope_Source is
     (Unknown_Source,
      ActivityPub_HTTP_Source,
      Legacy_Verified_Input_Source,
      ActivityPub_Derived_Source,
      Legacy_Import_Source,
      Internal_Source);

   Current_Sanitization_Schema : constant Positive := 1;
   Max_Sanitization_Attempts   : constant Positive := 3;

   function Parse_Kind (Name : String) return Job_Kind
     with Global => null;

   function Kind_Name (Kind : Job_Kind) return String
     with
       Global => null,
       Post =>
         (case Kind is
            when Unknown_Job          => Kind_Name'Result = "",
            when Input_Job            => Kind_Name'Result = "input",
            when Output_Job           => Kind_Name'Result = "output",
            when Message_Job          => Kind_Name'Result = "message",
            when Actor_Refresh_Job    => Kind_Name'Result = "actor_refresh",
            when Object_Request_Job   => Kind_Name'Result = "object_request",
            when Verify_Links_Job     => Kind_Name'Result = "verify_links",
            when Notify_Webhook_Job   => Kind_Name'Result = "notify_webhook",
            when Collect_Outbox_Job   => Kind_Name'Result = "collect_outbox",
            when Collect_Replies_Job  => Kind_Name'Result = "collect_replies",
            when Close_Question_Job   => Kind_Name'Result = "close_question",
            when Scheduled_Job        => Kind_Name'Result = "scheduled",
            when Webmention_Job       => Kind_Name'Result = "webmention",
            when RSS_Hashtag_Poll_Job =>
              Kind_Name'Result = "rss_hashtag_poll",
            when Instance_Policy_Probe_Job =>
              Kind_Name'Result = "instance_policy_probe",
            when Purge_Job            => Kind_Name'Result = "purge",
            when Fsck_Job             => Kind_Name'Result = "fsck",
            when Email_Job            => Kind_Name'Result = "email",
            when Ntfy_Job             => Kind_Name'Result = "ntfy",
            when Local_Delivery_Job   =>
              Kind_Name'Result = "local_delivery",
            when Account_Import_Job   =>
              Kind_Name'Result = "account_import",
            when Local_Action_Job     =>
              Kind_Name'Result = "local_action");

   function Parse_Scope (Name : String) return Queue_Scope
     with Global => null;

   function Scope_Name (Scope : Queue_Scope) return String
     with
       Global => null,
       Post =>
         (case Scope is
            when Unknown_Scope => Scope_Name'Result = "",
            when Global_Scope  => Scope_Name'Result = "global",
            when User_Scope    => Scope_Name'Result = "user");

   function Scope_Allows_Kind
     (Scope : Queue_Scope;
      Kind  : Job_Kind) return Boolean
     with
       Global => null,
       Post =>
         Scope_Allows_Kind'Result =
           ((Scope = Global_Scope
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
                       | Local_Action_Job));

   --  delta(ready, sigma) for the two cases that leave ready with the
   --  payload still alive.  It is a function into the state type: every
   --  kind names a state, and there is no value meaning "none".
   --
   --  It used to return No_Door | Remote_Door | Local_Door with an
   --  "others => No_Door" arm covering nineteen kinds.  No_Door is not
   --  a state; it was a way of saying delta is undefined here, and the
   --  payloads it covered reached terminal by falling through the last
   --  branch of the caller rather than by a rule of their own.
   --
   --  Every kind is written out on purpose.  A kind added to the type
   --  without a state fails the build, which is the only way a total
   --  function stays total.
   --
   --  Input_Job and Message_Job stop in terminal because their work is
   --  done in ready and produces other payloads: what reaches a reader
   --  is the Local_Delivery_Job they publish, not themselves.
   --
   --  Actor_Refresh_Job, Object_Request_Job, Collect_Outbox_Job,
   --  Collect_Replies_Job, Notify_Webhook_Job and Webmention_Job talk
   --  to a remote machine and fail for the reason deferred exists.
   --  They stop in terminal today, which is what this function has
   --  always done for them; moving them to egress is a decision about
   --  this server's business and is recorded in
   --  doc/spool-state-machine.md, not taken here.
   --  Does a payload of this kind still carry more than one
   --  destination?  One that does is not a payload yet: it is the act
   --  of producing them.  ingress expands it into one payload per
   --  destination, and only then can validation ask whether the
   --  recipient is blocked -- a question with no answer while there
   --  are several recipients.
   function V2_Expands (Kind : Job_Kind) return Boolean
   is (Kind in Input_Job | Message_Job)
     with Global => null;

   --  Lane is the lane of the destination's host, read only for a
   --  delivery to another server.
   function V2_State_For_Kind
     (Kind : Job_Kind;
      Lane : Dasyure_Spool_Helpers.V2_Lane)
      return Dasyure_Spool_Helpers.V2_Spool_State
   is
     (case Kind is
        when Output_Job                =>
          Dasyure_Spool_Helpers.V2_Egress_Of (Lane),
        when Local_Delivery_Job | Local_Action_Job =>
          Dasyure_Spool_Helpers.V2_Local,
        when Unknown_Job               => Dasyure_Spool_Helpers.V2_Terminal,
        when Input_Job                 => Dasyure_Spool_Helpers.V2_Terminal,
        when Message_Job               => Dasyure_Spool_Helpers.V2_Terminal,
        when Actor_Refresh_Job         => Dasyure_Spool_Helpers.V2_Terminal,
        when Object_Request_Job        => Dasyure_Spool_Helpers.V2_Terminal,
        when Verify_Links_Job          => Dasyure_Spool_Helpers.V2_Terminal,
        when Notify_Webhook_Job        => Dasyure_Spool_Helpers.V2_Terminal,
        when Collect_Outbox_Job        => Dasyure_Spool_Helpers.V2_Terminal,
        when Collect_Replies_Job       => Dasyure_Spool_Helpers.V2_Terminal,
        when Close_Question_Job        => Dasyure_Spool_Helpers.V2_Terminal,
        when Scheduled_Job             => Dasyure_Spool_Helpers.V2_Terminal,
        when Webmention_Job            => Dasyure_Spool_Helpers.V2_Terminal,
        when RSS_Hashtag_Poll_Job      => Dasyure_Spool_Helpers.V2_Terminal,
        when Instance_Policy_Probe_Job => Dasyure_Spool_Helpers.V2_Terminal,
        when Purge_Job                 => Dasyure_Spool_Helpers.V2_Terminal,
        when Fsck_Job                  => Dasyure_Spool_Helpers.V2_Terminal,
        when Email_Job                 => Dasyure_Spool_Helpers.V2_Terminal,
        when Ntfy_Job                  => Dasyure_Spool_Helpers.V2_Terminal,
        --  One line of an uploaded account list: its work is the
        --  follow, mute or block it performs in ready.
        when Account_Import_Job        => Dasyure_Spool_Helpers.V2_Terminal)
     with Global => null;

   function Requires_User_Reference
     (Kind  : Job_Kind;
      Scope : Queue_Scope) return Boolean
     with
       Global => null,
       Post =>
         Requires_User_Reference'Result =
           (Scope = User_Scope or else Kind in Output_Job | Ntfy_Job);

   function Is_Forbidden_Top_Level_Field
     (Kind : Job_Kind;
      Name : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Forbidden_Top_Level_Field'Result =
           (Name = "ntid"
            or else Name = "retries"
            or else (Kind = Output_Job and then Name = "seckey")
            or else
              (Kind = Ntfy_Job
               and then
                 (Name = "ntfy_server" or else Name = "ntfy_token")));

   function Is_Allowed_Request_Field (Name : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Allowed_Request_Field'Result =
           (Name = "method"
            or else Name = "uri"
            or else Name = "path"
            or else Name = "host"
            or else Name = "date"
            or else Name = "digest"
            or else Name = "content-type"
            or else Name = "accept");

   function Is_Forbidden_Request_Field (Name : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Forbidden_Request_Field'Result =
           not Is_Allowed_Request_Field (Name);

   --  Closed lexical grammar for the authority and origin-form request
   --  target persisted in an acquired envelope.  DNS resolution and the
   --  public-address recheck remain an outbound-network responsibility.
   function Valid_Request_Host (Value : String) return Boolean
     with
       Global => null,
       Post =>
         (if Valid_Request_Host'Result then Value'Length in 1 .. 253);

   function Valid_Request_Target
     (Value       : String;
      Allow_Query : Boolean) return Boolean
     with
       Global => null,
       Post =>
         (if Valid_Request_Target'Result then
            Value'Length in 1 .. 4_096
            and then Value (Value'First) = '/');

   function Request_Path_Matches_URI
     (URI  : String;
      Path : String) return Boolean
     with Global => null;

   --  Decimal, octal, hexadecimal and shortened IPv4 spellings are accepted
   --  by common resolvers even when they do not look like dotted decimal.
   --  This pure recognizer lets the runtime parser treat every such authority
   --  as an IP literal and apply the public-address policy to its result.
   function Looks_Like_Legacy_IPv4_Literal (Value : String) return Boolean
     with
       Global => null,
       Pre => Value'Length <= 253;

   function Envelope_Input_Valid
     (Scope           : Queue_Scope;
      Kind            : Job_Kind;
      UID_Length      : Natural;
      Verified_Length : Natural) return Boolean
     with
       Global => null,
       Post =>
         Envelope_Input_Valid'Result =
           (Scope_Allows_Kind (Scope, Kind)
            and then
              (if Requires_User_Reference (Kind, Scope) then
                 UID_Length > 0
               else
                 UID_Length = 0)
            and then
              (Kind /= Input_Job or else Verified_Length > 0));

   function Parse_Form (Name : String) return Envelope_Form
     with Global => null;

   function Form_Name (Form : Envelope_Form) return String
     with Global => null;

   function Parse_Source (Name : String) return Envelope_Source
     with Global => null;

   function Source_Name (Source : Envelope_Source) return String
     with Global => null;

   function V2_State_Allows_Form
     (State : Dasyure_Spool_Helpers.V2_Spool_State;
      Form  : Envelope_Form) return Boolean
     with Global => null;

   function V2_Source_Allows_Form
     (Source : Envelope_Source;
      Form   : Envelope_Form) return Boolean
     with Global => null;

   function V2_Source_Allows_Kind
     (Source : Envelope_Source;
      Kind   : Job_Kind) return Boolean
     with Global => null;

   function V2_Authentication_Context_Valid
     (Source              : Envelope_Source;
      Verified_Key_Length : Natural) return Boolean
     with Global => null;

   function Is_Allowed_V2_Top_Level_Field
     (Name : String) return Boolean
     with Global => null;

   --  Why a control is waiting or stopped, when another machine was the
   --  reason: "dns-unresolved mastodon.uno", "http-503 ...".  Present
   --  only when there is one, so every other control reads as before.
   Max_Last_Error_Length : constant := 200;

   function Valid_Last_Error (Value : String) return Boolean is
     (Value'Length in 1 .. Max_Last_Error_Length
      and then (for all C of Value => C in ' ' .. '~'))
     with Global => null;

   function Is_Forbidden_V2_Top_Level_Field
     (Name : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Forbidden_V2_Top_Level_Field'Result =
           not Is_Allowed_V2_Top_Level_Field (Name);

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
     with Global => null;
end Dasyure_Spool_Envelope_Helpers;
