with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_Purge;
with Stabbypossum_Instance_Policy_Helpers;
with Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Queue_Common;
with Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Gate;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Storage;

package body Stabbypossum_Spool_Validator is
   package IO renames Stabbypossum_Spool_IO.V2;
   package Envelope renames Stabbypossum_Spool_Envelope.V2;
   use type IO.Transition_Status;
   use type Envelope.Envelope_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   use type Stabbypossum_Instance_Policy_Helpers.Opaque_Activity_Action;
   use type Stabbypossum_Remote_Policy.Gate_Action;

   function String_Field
     (Object : Stabbypossum_JSON.Value; Name : String; Default : String := "")
      return String renames Stabbypossum_Queue_Common.String_Field;
   function Object_Field
     (Object : Stabbypossum_JSON.Value; Name : String) return Stabbypossum_JSON.Value
     renames Stabbypossum_Queue_Common.Object_Field;

   procedure Validate
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Partition : in out IO.Partition_Handle;
      Job       : in out IO.Physical_Job;
      Now_Us    : IO.V2_Timestamp;
      Result    : out Validator_Result)
   is
      Decoded  : Envelope.Decoded_Envelope;
      Status   : Envelope.Envelope_Status;
      Verdict  : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
      --  True when this payload has no sender to judge: the checks
      --  below are about a sender, and a payload without one passes.
      Nothing_To_Check : Boolean := False;
      Rejected : Boolean := False;
      Reason   : Unbounded_String := To_Unbounded_String ("passed");
      --  Who made a rejection, and as what: the signer alone in the line
      --  read as the culprit when the author or the boosted one was.
      Culprit      : Unbounded_String;
      Culprit_Role : Unbounded_String;

      procedure Blame (Who, Role : String) is
      begin
         if Length (Culprit) = 0 and then Who /= "" then
            Culprit := To_Unbounded_String (Who);
            Culprit_Role := To_Unbounded_String (Role);
         end if;
      end Blame;

      procedure Log (Level_Info : Boolean; Event : String; Extra : String) is
      begin
         if Level_Info then
            Stabbypossum_Log.Info_XULF
              (Context => "spool-v2.validation", Event => Event,
               Reason  => To_String (Reason),
               File    => "src/storage/stabbypossum_spool_validator.adb",
               Line    => 1,
               Site    => "xulf-2a6d8e13-7c4f-4b95-8e1a-0d3b5f7c9a24",
               Extra   => Extra & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "partition,queue-id,actor,retry");
         else
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.validation", Event => Event,
               Reason  => To_String (Reason),
               File    => "src/storage/stabbypossum_spool_validator.adb",
               Line    => 1,
               Site    => "xulf-9b1f4c27-5e8a-4d63-a7c0-6f2e8d1b3a59",
               Extra   => Extra & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "partition,queue-id,actor,retry");
         end if;
      end Log;
   begin
      Result := Validator_IO_Failure;
      if not IO.Is_Claimed (Job) then
         Result := No_Validation_Job;
         return;
      end if;
      Envelope.Decode
        (IO.Payload (Job), Stabbypossum_Spool_Helpers.V2_Validation,
         IO.Queue_ID (Job), Decoded, Status);
      if Status /= Envelope.Envelope_OK then
         Reason := To_Unbounded_String ("envelope-not-readable");
         Rejected := True;
      elsif Stabbypossum_Spool_Envelope_Helpers."="
        (Envelope.Form (Decoded),
         Stabbypossum_Spool_Envelope_Helpers.Acquired_Form)
      then
         --  ingress hands everything here, cleaned or not.  One that
         --  arrives still raw is one it could not clean in its allowed
         --  attempts: it stops, and this is the state whose job it is
         --  to say so.  ingress has no arc to terminal of its own, so
         --  without this the payload would be handed back and forth
         --  for ever.
         Reason := To_Unbounded_String ("not-sanitized");
         Rejected := True;
      elsif Envelope.Kind (Decoded) /=
        Stabbypossum_Spool_Envelope_Helpers.Input_Job
      then
         --  Not an input control: there is no sender to check, so the
         --  checks below do not apply to it.  Saying only "nothing to
         --  validate" and letting them run anyway rejected every one of
         --  them for a missing actor -- twenty-nine payloads into
         --  terminal in one smoke run, all of them fine.
         Reason := To_Unbounded_String ("nothing-to-validate");
         Nothing_To_Check := True;
      end if;

      declare
         --  validation runs before ingress, so most payloads here are
         --  still raw: their data is the body as it arrived, not a
         --  cleaned message, and reading data.message on one raised --
         --  which the handler below swallowed, leaving the payload
         --  claimed and invisible.  The canonical fields are read only
         --  when there are canonical fields to read.
         Raw_Form : constant Boolean :=
           Stabbypossum_Spool_Envelope_Helpers."="
             (Envelope.Form (Decoded),
              Stabbypossum_Spool_Envelope_Helpers.Acquired_Form);
         Data     : constant Stabbypossum_JSON.Value :=
           (if Raw_Form then Stabbypossum_JSON.Create_Object
            else Envelope.Data (Decoded));
         Message  : constant Stabbypossum_JSON.Value :=
           (if Raw_Form then Stabbypossum_JSON.Create_Object
            else Object_Field (Data, "message"));
         Object   : constant Stabbypossum_JSON.Value :=
           (if Raw_Form then Stabbypossum_JSON.Create_Object
            else Object_Field (Message, "object"));
         --  validation runs before ingress now, so the payload here is
         --  usually still raw: data is the body as it arrived, not the
         --  cleaned message, and data.message.actor does not exist yet.
         --  The sender is in the envelope either way, which is where
         --  this asks first.  Reading the cleaned message and finding
         --  nothing used to raise, the handler swallowed it, and the
         --  payload was left claimed and invisible for the life of the
         --  process.
         --  Two of them, and both are asked.  The signature names who
         --  handed us the activity; the activity names who wrote it.
         --  They are the same host almost always and different when one
         --  instance forwards another's work -- and checking only the
         --  signer would let a nuked author through the moment somebody
         --  else relayed them.
         Key_Actor : constant String := Envelope.Verified_Key_ID (Decoded);
         Msg_Actor : constant String := String_Field (Message, "actor");
         --  A boost carries somebody else's post.  The Announce is
         --  signed and written by whoever boosted it -- both innocent --
         --  and the blocked author is inside, in the object it points
         --  at.  The object is a URL as often as it is an embedded
         --  thing, and either way the host is in it, so this asks the
         --  object's own author, its id, and the bare string, in that
         --  order.
         --  A group relays a Create: Lemmy's Announce carries the Create
         --  of a Page, and the author is inside that, not on the Create.
         --  Read off the Create, the author was the Create's id -- the
         --  group's own server -- and a blocked account came in through
         --  every community it wrote in.
         Inner : constant Stabbypossum_JSON.Value :=
           (if String_Field (Object, "type") = "Create"
              or else String_Field (Object, "type") = "Update"
            then Object_Field (Object, "object")
            else Stabbypossum_JSON.Create_Null);
         Object_Author : constant String :=
           (if String_Field (Inner, "attributedTo") /= ""
            then String_Field (Inner, "attributedTo")
            elsif String_Field (Object, "attributedTo") /= ""
            then String_Field (Object, "attributedTo")
            elsif String_Field (Object, "id") /= ""
            then String_Field (Object, "id")
            else String_Field (Message, "object"));
         Actor    : constant String :=
           (if Key_Actor /= "" then Key_Actor else Msg_Actor);
         Common   : constant String :=
           Stabbypossum_Log.Field ("partition", IO.Partition_Name (Partition))
           & Stabbypossum_Log.Field ("queue-id", IO.Queue_ID (Job))
           & Stabbypossum_Log.Field ("actor", (if Actor = "" then "n/a" else Actor))
           & Stabbypossum_Log.Field ("activity-type", String_Field (Message, "type"))
           & Stabbypossum_Log.Field ("activity-id", String_Field (Message, "id"));
         Manual_Nuke, Auto_Nuke, Opaque_Reject : Boolean := False;
         --  The remote policy table, asked of a cleaned payload only.
         Policy    : Stabbypossum_Remote_Policy_Gate.Verdict;
         Data_Copy : Stabbypossum_JSON.Value := Data;
         Payload   : Unbounded_String;
         Encoded   : Envelope.Envelope_Status;
         Move      : IO.Transition_Status;
      begin
         if not Rejected and then not Nothing_To_Check and then Actor = ""
         then
            Reason := To_Unbounded_String ("actor-missing");
            Rejected := True;
         end if;
         if not Rejected and then not Nothing_To_Check then
            --  1. manual instance block
            Manual_Nuke :=
              Stabbypossum_Storage.Is_Instance_Manually_Blocked (Config, Actor)
              or else (Msg_Actor /= ""
                       and then Stabbypossum_Storage
                                  .Is_Instance_Manually_Blocked
                                    (Config, Msg_Actor))
              or else (Object_Author /= ""
                       and then Stabbypossum_Storage
                                  .Is_Instance_Manually_Blocked
                                    (Config, Object_Author));
            --  2. automatic instance block.  Nothing here readmits any
            --  more: an instance in this state is refused at the door,
            --  so its traffic does not reach this far, and what used to
            --  be read as proof of readmission never was any.  The
            --  daily sweep asks the probes and lifts the block when
            --  they answer clear.  This check stays as the second line
            --  behind the door.
            Auto_Nuke :=
              Stabbypossum_Storage.Is_Instance_Automatically_Blocked
                (Config, Actor)
              or else (Msg_Actor /= ""
                       and then Stabbypossum_Storage
                                  .Is_Instance_Automatically_Blocked
                                    (Config, Msg_Actor))
              or else (Object_Author /= ""
                       and then Stabbypossum_Storage
                                  .Is_Instance_Automatically_Blocked
                                    (Config, Object_Author));
            --  3. opaque-instance signal: no longer a rejection.  What
            --  an opaque instance sends is held at reception and reaches
            --  the validator only once its due date has come, so the
            --  standing has already been answered -- in time, which is
            --  the only penalty there is.  A nuke is a different thing
            --  and still refuses, above.
            Opaque_Reject := False;
            if Manual_Nuke then
               Reason := To_Unbounded_String ("manual-instance-nuke");
               if Stabbypossum_Storage.Is_Instance_Manually_Blocked
                    (Config, Actor)
               then
                  Blame (Actor, "signer");
               elsif Msg_Actor /= ""
                 and then Stabbypossum_Storage.Is_Instance_Manually_Blocked
                            (Config, Msg_Actor)
               then
                  Blame (Msg_Actor, "actor");
               else
                  Blame (Object_Author, "object-author");
               end if;
            elsif Auto_Nuke then
               Reason := To_Unbounded_String ("automatic-instance-nuke");
               if Stabbypossum_Storage.Is_Instance_Automatically_Blocked
                    (Config, Actor)
               then
                  Blame (Actor, "signer");
               elsif Msg_Actor /= ""
                 and then Stabbypossum_Storage
                            .Is_Instance_Automatically_Blocked
                              (Config, Msg_Actor)
               then
                  Blame (Msg_Actor, "actor");
               else
                  Blame (Object_Author, "object-author");
               end if;
            elsif Opaque_Reject then
               Reason := To_Unbounded_String ("opaque-instance-signal");
            end if;
            --  4. an account block, in either direction.  The envelope
            --  names one local account: on the way in it is the reader,
            --  on the way out it is the author.  A block refuses and
            --  severs, so it stops the payload whichever way it points
            --  -- somebody I blocked must not reach me, and somebody I
            --  blocked must not hear from me either.
            --
            --  A mute is not here on purpose.  A mute hides, it does not
            --  refuse: the payload arrives and delivery leaves it out of
            --  that reader's timeline, because it is one reader's
            --  preference and another may want to read the same message.
            if not Rejected then
               declare
                  Local : Stabbypossum_Storage.User;
                  UID : constant String := Envelope.UID (Decoded);
                  Target : constant String :=
                    String_Field (Data, "target_actor");

                  function Blocks (Other : String) return Boolean is
                    (Other /= ""
                     and then Stabbypossum_Storage.Is_Blocked (Local, Other));
               begin
                  if UID /= ""
                    and then Stabbypossum_Storage.Open_User (Config, UID, Local)
                    and then (Blocks (Actor)
                              or else Blocks (Msg_Actor)
                              or else Blocks (Object_Author)
                              or else Blocks (Target))
                  then
                     Reason := To_Unbounded_String ("account-blocked");
                     Rejected := True;
                     declare
                        Who : constant String :=
                          (if Blocks (Actor) then Actor
                           elsif Blocks (Msg_Actor) then Msg_Actor
                           elsif Blocks (Object_Author) then Object_Author
                           else Target);
                        Role : constant String :=
                          (if Blocks (Actor) then "signer"
                           elsif Blocks (Msg_Actor) then "actor"
                           elsif Blocks (Object_Author) then "object-author"
                           else "target");
                     begin
                        --  Only a None row blocks; say whether it also
                        --  holds a Purge.
                        Blame
                          (Who,
                           Role
                           & (if Stabbypossum_Purge.Covers (Config, Who, UID)
                              then "/purge-row" else "/none-row"));
                     end;
                  end if;
               exception
                  when others =>
                     null;
               end;
            end if;

            --  4b. a row with Purge: nothing of its author is taken in,
            --  so what was cleared does not come back -- anywhere for a
            --  row of the instance or the administrator, in this
            --  partition only for its user's own row.  Terminal's
            --  retention removes the refused payload at its next pass.
            if not Rejected
              and then
                (Stabbypossum_Purge.Covers
                   (Config, Actor, Envelope.UID (Decoded))
                 or else Stabbypossum_Purge.Covers
                           (Config, Msg_Actor, Envelope.UID (Decoded))
                 or else Stabbypossum_Purge.Covers
                           (Config, Object_Author, Envelope.UID (Decoded)))
            then
               Reason := To_Unbounded_String ("purged-source");
               Rejected := True;
               if Stabbypossum_Purge.Covers
                    (Config, Actor, Envelope.UID (Decoded))
               then
                  Blame (Actor, "signer");
               elsif Stabbypossum_Purge.Covers
                       (Config, Msg_Actor, Envelope.UID (Decoded))
               then
                  Blame (Msg_Actor, "actor");
               else
                  Blame (Object_Author, "object-author");
               end if;
            end if;

            Rejected := Rejected
              or else Manual_Nuke or else Auto_Nuke or else Opaque_Reject;
         end if;

         --  5. what goes into one reader's timeline -- home, groups,
         --  notifications -- is that reader's, whatever road brought it:
         --  a delivery, a community's outbox read when it was followed,
         --  a thread fetched for context.  Its author is in the status it
         --  would show, and one the reader blocked, or one on an instance
         --  that is blocked, does not go in.  Everything is taken in at
         --  the door, so no sender is ever answered with a refusal for
         --  what a reader decided; it is set aside here.
         --
         --  Two notifications are about the relationship itself and are
         --  let through: being blocked and being unfollowed.  Whoever
         --  blocks the reader is recorded as blocked too, and without
         --  this the reader would never learn who did.
         if not Rejected
           and then Envelope.Kind (Decoded) =
             Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job
           and then String_Field (Data, "operation") = "upsert"
           and then (String_Field (Data, "timeline") = "home"
                     or else String_Field (Data, "timeline") = "groups"
                     or else String_Field (Data, "timeline") = "notifications"
                     or else String_Field (Data, "timeline") = "federated")
         then
            declare
               Projection : constant Stabbypossum_JSON.Value :=
                 Object_Field (Data, "projection");
               Author : constant String :=
                 String_Field (Object_Field (Projection, "account"), "uri");
               Reblogged : constant String :=
                 String_Field
                   (Object_Field (Object_Field (Projection, "reblog"), "account"),
                    "uri");
               --  A notification carries the status it is about.
               Notified : constant String :=
                 String_Field
                   (Object_Field (Object_Field (Projection, "status"), "account"),
                    "uri");
               Relationship : constant Boolean :=
                 String_Field (Data, "timeline") = "notifications"
                 and then (String_Field (Projection, "type") = "block"
                           or else String_Field (Projection, "type") = "unfollow");
               UID : constant String := Envelope.UID (Decoded);
               Local : Stabbypossum_Storage.User;
               Has_Local : constant Boolean :=
                 UID /= "" and then Stabbypossum_Storage.Open_User (Config, UID, Local);

               --  Purge goes into no timeline of whom it holds for, the
               --  relationship notices included; the rest is one reader's.
               function Unwanted (Who : String) return String is
               begin
                  if Who = "" then
                     return "";
                  elsif Stabbypossum_Purge.Covers (Config, Who, UID) then
                     return "author-purged";
                  elsif not Has_Local or else Relationship then
                     return "";
                  elsif Stabbypossum_Storage.Is_Blocked (Local, Who) then
                     return "author-blocked";
                  elsif Stabbypossum_Storage.Is_Instance_Manually_Blocked
                          (Config, Who)
                    or else Stabbypossum_Storage.Is_Instance_Automatically_Blocked
                              (Config, Who)
                  then
                     return "author-instance-blocked";
                  end if;
                  return "";
               end Unwanted;
            begin
               declare
                  Why : constant String :=
                    (if Unwanted (Author) /= "" then Unwanted (Author)
                     elsif Unwanted (Reblogged) /= "" then Unwanted (Reblogged)
                     else Unwanted (Notified));
               begin
                  if Why /= "" then
                     Reason := To_Unbounded_String (Why);
                     Rejected := True;
                     if Unwanted (Author) /= "" then
                        Blame (Author, "author");
                     elsif Unwanted (Reblogged) /= "" then
                        Blame (Reblogged, "boosted-author");
                     else
                        Blame (Notified, "notified-author");
                     end if;
                  end if;
               end;
            exception
               when others =>
                  null;
            end;
         end if;

         --  6. the remote policy table: a maximum of 0 stops it, a
         --  latency holds it in tarpit, a maximum queues it in rate.
         --  Asked only of a cleaned payload: a raw one comes back here
         --  once ingress has cleaned it.
         if not Rejected and then Status = Envelope.Envelope_OK
           and then not Raw_Form
         then
            Policy := Stabbypossum_Remote_Policy_Gate.At_Validation
              (Config     => Config,
               Kind       => Envelope.Kind (Decoded),
               Source     => Envelope.Source (Decoded),
               UID        => Envelope.UID (Decoded),
               Key_ID     => Envelope.Verified_Key_ID (Decoded),
               Data       => Data,
               Created_Us => Long_Long_Integer (Envelope.Created_Us (Decoded)),
               Now_Us     => Long_Long_Integer (Now_Us));
            if Policy.Action = Stabbypossum_Remote_Policy.Stop then
               --  One rate counted had waited its latency in tarpit when
               --  the block came.
               Reason := To_Unbounded_String
                 (if Stabbypossum_Remote_Policy_Gate.Rate_Counted (Data)
                  then "remote-policy-block-after-tarpit"
                  else "remote-policy-block");
               Rejected := True;
               --  Whose row (Remote_Policy_Gate.Who): on the way out the
               --  destination's -- a post of ours not sent to a blocked
               --  server, the author read as the culprit -- on the way in
               --  the signer's, or the actor's when nothing was signed.
               if Envelope.Kind (Decoded) =
                    Stabbypossum_Spool_Envelope_Helpers.Output_Job
               then
                  Blame
                    ((if String_Field (Data, "target_actor") /= ""
                      then String_Field (Data, "target_actor")
                      else String_Field (Data, "inbox")),
                     "destination");
               elsif Key_Actor /= "" then
                  Blame (Key_Actor, "signer");
               else
                  Blame (Msg_Actor, "actor");
               end if;
            end if;
         end if;

         Stabbypossum_JSON.Set_Field (Verdict, "schema", Integer'(1));
         Stabbypossum_JSON.Set_Field (Verdict, "verdict", (if Rejected then "rejected" else "passed"));
         Stabbypossum_JSON.Set_Field (Verdict, "reason", To_String (Reason));
         Stabbypossum_JSON.Set_Field (Verdict, "manual_nuke", Manual_Nuke);
         Stabbypossum_JSON.Set_Field (Verdict, "automatic_nuke", Auto_Nuke);
         Stabbypossum_JSON.Set_Field (Verdict, "opaque_rejected", Opaque_Reject);
         Stabbypossum_JSON.Set_Field (Verdict, "validated_us", Long_Long_Integer (Now_Us)'Image);

         --  The verdict is written into the payload only when the
         --  payload is canonical.  Re-encoding a raw one as canonical
         --  would throw away the body ingress still has to clean.  Only
         --  an input carries the verdict -- the other kinds have no such
         --  field -- and any kind going to rate carries the hour it came
         --  there: past its expiry in rate it goes to terminal.
         if Status = Envelope.Envelope_OK and then not Raw_Form then
            declare
               Input : constant Boolean :=
                 Envelope.Kind (Decoded) = Stabbypossum_Spool_Envelope_Helpers.Input_Job;
               To_Rate : constant Boolean :=
                 not Rejected
                 and then Policy.Action = Stabbypossum_Remote_Policy.Queue_For_Rate;
            begin
               if Input then
                  Stabbypossum_JSON.Set_Field (Data_Copy, "validation", Verdict);
               end if;
               if To_Rate then
                  Stabbypossum_Remote_Policy_Gate.Mark_Rate_Since
                    (Data_Copy, Long_Long_Integer (Now_Us));
               end if;
               if Input or else To_Rate then
                  Envelope.Encode_Canonical
                    (State                 => (if Rejected then Stabbypossum_Spool_Helpers.V2_Terminal
                                               else Stabbypossum_Spool_Helpers.V2_Ready),
                     Queue_ID              => IO.Queue_ID (Job),
                     Logical_ID            => Envelope.Logical_ID (Decoded),
                     Scope                 => Envelope.Scope (Decoded),
                     Kind                  => Envelope.Kind (Decoded),
                     UID                   => Envelope.UID (Decoded),
                     Source                => Envelope.Source (Decoded),
                     Verified_Key_ID       => Envelope.Verified_Key_ID (Decoded),
                     Created_Us            => Envelope.Created_Us (Decoded),
                     Due_Us                => Envelope.Due_Us (Decoded),
                     Retry_Count           => Envelope.Retry_Count (Decoded),
                     Sanitization_Attempts => Envelope.Sanitization_Attempts (Decoded),
                     Last_Result           => Envelope.Last_Result (Decoded),
                     Data                  => Data_Copy,
                     Payload               => Payload,
                     Status                => Encoded);
                  if Encoded = Envelope.Envelope_OK then
                     IO.Replace_Claimed (Partition, Job, To_String (Payload), Move);
                  end if;
                  if Encoded /= Envelope.Envelope_OK
                    or else Move /= IO.Transition_Succeeded
                  then
                     --  The verdict is informational, and without the hour
                     --  rate reckons the expiry from the end of the
                     --  latency, as it did before: the job still moves on.
                     Log (False, "verdict-not-recorded",
                          Common
                          & Stabbypossum_Log.Field
                            ("encoded", Envelope.Envelope_Status'Image (Encoded))
                          & Stabbypossum_Log.Field
                            ("moved",
                             (if Encoded = Envelope.Envelope_OK
                              then IO.Transition_Status'Image (Move) else "n/a")));
                  end if;
               end if;
            end;
         end if;

         --  delta(validation, sigma), four cases:
         --
         --    terminal     something is blocked
         --    ingress      it came from another instance and is still
         --                 raw, so it has to be cleaned
         --    scheduling   its hour has not come
         --    ready        its hour has come
         --
         --  validation runs before ingress on purpose: nothing is
         --  cleaned that is going to be thrown away.
         declare
            use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Form;
            Raw : constant Boolean :=
              Envelope.Form (Decoded) =
                Stabbypossum_Spool_Envelope_Helpers.Acquired_Form;
            Later : constant Boolean := Envelope.Due_Us (Decoded) > Now_Us;
            Held : constant Boolean :=
              Policy.Action = Stabbypossum_Remote_Policy.Hold;
            Queued : constant Boolean :=
              Policy.Action = Stabbypossum_Remote_Policy.Queue_For_Rate;
            Target : constant Stabbypossum_Spool_Helpers.V2_Spool_State :=
              (if Rejected then Stabbypossum_Spool_Helpers.V2_Terminal
               elsif Raw then Stabbypossum_Spool_Helpers.V2_Ingress
               elsif Held then Stabbypossum_Spool_Helpers.V2_Tarpit
               elsif Queued then Stabbypossum_Spool_Helpers.V2_Rate
               elsif Later then Stabbypossum_Spool_Helpers.V2_Scheduling
               else Stabbypossum_Spool_Helpers.V2_Ready);
            Why : constant Stabbypossum_Spool_Helpers.V2_Transition_Reason :=
              (if Rejected then Stabbypossum_Spool_Helpers.V2_Validate_Invalid
               elsif Raw then Stabbypossum_Spool_Helpers.V2_Sanitize_Validation
               elsif Held then Stabbypossum_Spool_Helpers.V2_Validate_Tarpit
               elsif Queued then Stabbypossum_Spool_Helpers.V2_Validate_Rate
               elsif Later then Stabbypossum_Spool_Helpers.V2_Validate_Scheduled
               else Stabbypossum_Spool_Helpers.V2_Validate_Passed);
            Due : constant IO.V2_Timestamp :=
              (if Rejected or else Raw then IO.Due_Us (Job)
               elsif Held then IO.V2_Timestamp
                 (Stabbypossum_Remote_Policy_Gate.Tarpit_Due (Policy.Until_Us))
               elsif Queued then Now_Us
               else IO.Due_Us (Job));
         begin
            IO.Move_Claimed (Partition, Job, Target, Why, Due, Move);
         end;
         if Move /= IO.Transition_Succeeded then
            Log (False, "move-failed", Common);
            return;
         end if;
         Result := (if Rejected then Validation_Rejected else Validation_Passed);
         Log (True, (if Rejected then "rejected" else "passed"),
              Common
              & (if Rejected and then Length (Culprit) > 0
                 then Stabbypossum_Log.Field ("rejected-party", To_String (Culprit))
                      & Stabbypossum_Log.Field
                          ("party-role", To_String (Culprit_Role))
                 else ""));
      end;
   exception
      when others =>
         Result := Validator_IO_Failure;
   end Validate;
end Stabbypossum_Spool_Validator;
