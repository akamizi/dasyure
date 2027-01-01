with Native_HTTP_Client;
with Ada.Calendar;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Real_Time;
with Dasyure_Local_Purge_Publisher;
with Dasyure_Actor;
with Dasyure_Legacy_Fields;
with Dasyure_Account_Lists;
use type Dasyure_Account_Lists.Import_Outcome;
with Dasyure_Dead_Instances;
with Dasyure_Followers_Sync;
with Dasyure_Groups.Federation;
with Dasyure_HTTP_Out_Helpers;
with Dasyure_JSON;
with Dasyure_Maintenance;
with Dasyure_Outbound_Timing;
with Dasyure_Protocol_Health;
separate (Dasyure_Queue)
   procedure Process_Queue_Item
     (Config   : Dasyure_Server_Config.Server_Config;
      Item     : in out Dasyure_JSON.Value;
      Has_User : Boolean;
      User     : Dasyure_Storage.User;
      Principal_UID : String;
      Verified_Key_ID : String;
      Envelope_Source :
        Dasyure_Spool_Envelope_Helpers.Envelope_Source;
      Parent_Job_ID : String;
      Parent_Order_Key : String;
      Count    : in out Natural;
      Outcome  : out Dasyure_Spool_Helpers.Job_Result)
   is
      use Dasyure_JSON;

      --  Whether the cached actor carries the counts Actor_Get_Collections
      --  adds, or the mark that they were asked and could not be had (a
      --  key fetch stores it without either).
      function Cached_Actor_Has_Counts
        (Config : Dasyure_Server_Config.Server_Config;
         Actor  : String) return Boolean
      is
         Cached : Dasyure_JSON.Value;
      begin
         return Dasyure_Storage.Get_Object (Config, Actor, Cached)
           and then (Has_Field (Cached, "followers_count")
                     or else Has_Field (Cached, "instance_counts_asked"));
      end Cached_Actor_Has_Counts;

      --  The first 240 bytes of a response body, printable ASCII only.
      function Response_Excerpt (Text : String) return String is
         Last : constant Integer :=
           (if Text'Length > 240 then Text'First + 239 else Text'Last);
         Result : String (1 .. Integer'Max (0, Last - Text'First + 1));
      begin
         for I in Result'Range loop
            Result (I) :=
              (if Text (Text'First + I - 1) in ' ' .. '~'
               then Text (Text'First + I - 1) else ' ');
         end loop;
         return Result;
      end Response_Excerpt;
      use type
        Dasyure_Local_Delivery_Emission_Helpers
          .Pending_Status_Update_Action;
      use type Dasyure_Spool_Envelope_Helpers.Envelope_Source;

      --  Who wrote what this delivery carries.  A projection of a note
      --  names its author in attributedTo; an activity names it in
      --  actor.  Either way it is one account, which is what makes the
      --  question answerable here and not before the payload was
      --  expanded into one per reader.
      function Muted_Author
        (Reader : Dasyure_Storage.User;
         Job    : Dasyure_JSON.Value) return Boolean
      is
         Projection : constant Dasyure_JSON.Value :=
           Object_Field (Job, "projection");
         Author : constant String :=
           (if String_Field (Projection, "attributedTo") /= ""
            then String_Field (Projection, "attributedTo")
            else String_Field (Projection, "actor"));
      begin
         return Author /= ""
           and then Dasyure_Storage.Is_Muted (Reader, Author);
      exception
         when others =>
            return False;
      end Muted_Author;

      --  One local delivery, one reader, one projection.  If the
      --  projection says its text is Markdown, this is where it stops
      --  being Markdown.
      Type_Name : constant String := String_Field (Item, "type", "output");
      Message   : constant Dasyure_JSON.Value := Object_Field (Item, "message");
      Request   : constant Dasyure_JSON.Value := Object_Field (Item, "req");
      Retries   : constant Natural := Natural_Field (Item, "retries");
      P_Status  : constant Integer :=
        Integer (Natural_Field (Item, "p_status"));
      Result    : Input_Result;

      function Queued_Message_Is_Poll_Vote return Boolean is
         Object : constant Dasyure_JSON.Value := Object_Field (Message, "object");
         Parent : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
         Parent_ID : constant String := In_Reply_To (Object);
      begin
         return Dasyure_Instance_Policy_Helpers.Is_Poll_Vote_Shape
           (String_Field (Message, "type"), Object_Type (Object),
            String_Field (Object, "name") /= "",
            Parent_ID /= ""
            and then Dasyure_Storage.Get_Object (Config, Parent_ID, Parent)
            and then Object_Type (Parent) = "Question");
      end Queued_Message_Is_Poll_Vote;

      type Federated_Store_Result is
        (Federated_Applied, Federated_Rejected, Federated_Retry);

      function Store_Public_Federated
        (Publish_Delete_View : Boolean := True) return Federated_Store_Result
      is
         Activity_Type : constant String :=
           String_Field (Message, "type");
         Object : constant Dasyure_JSON.Value := Object_Field (Message, "object");
         Actor : constant String := String_Field (Message, "actor");
         --  The community rule reads only stored objects, which are nobody's
         --  in particular.
         Nobody : Dasyure_Storage.User;

         function Store_Content
           (Candidate : Dasyure_JSON.Value;
            Announcer : String := "";
            Expected_Author : String := "";
            Replace_Canonical : Boolean := False) return Federated_Store_Result
         is
            Stored_Object : Dasyure_JSON.Value := Candidate;
            ID : constant String := String_Field (Candidate, "id");
            Kind : constant String := Object_Type (Candidate);
            Author : constant String := Attributed_To (Candidate);
            Existing : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            Evidence : Dasyure_Delete_Evidence.Evidence_State;
            Upsert_Action : Dasyure_Delete_Evidence_Helpers.Upsert_Action;

            function Publish_Federated return Boolean is
               Projection : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            begin
               Projection := Dasyure_Status_Projection.Timeline.For_Timeline
                 (Config, Nobody, Stored_Object, Announcer);
               if Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value then
                  return False;
               end if;
               return Dasyure_Queue_Publisher.Publish_Local_Delivery
                 (Base            => To_String (Config.Basedir),
                  UID             => "",
                  Parent_Job_ID   => Parent_Job_ID,
                  Timeline        => Dasyure_Local_Delivery.Federated_Timeline,
                  Operation       => Dasyure_Local_Delivery.Upsert_Operation,
                  Entry_Key       => Parent_Order_Key,
                  Mutation_Key    => Parent_Order_Key,
                  Entry_ID        => ID,
                  Object_ID       => ID,
                  Revision        =>
                    Dasyure_Status_Projection.Revision (Projection),
                  Projection_Type => Dasyure_Local_Delivery.Status_Projection,
                  Projection      => Projection);
            end Publish_Federated;
         begin
            if Dasyure_JSON.Kind (Candidate) /= Dasyure_JSON.Object_Value
              or else ID = ""
              or else not Dasyure_ActivityPub_Helpers
                .Is_Safe_Actor_Or_ID_URI (ID)
              or else not Dasyure_ActivityPub_Helpers.Is_Post_Type
                (Kind)
              or else not Is_Public (Candidate)
              or else Author = ""
              or else
                not Dasyure_Inbound_Signature_Helpers.Same_Origin (ID, Author)
              or else
                (Expected_Author /= "" and then Author /= Expected_Author)
            then
               return Federated_Rejected;
            end if;

            --  The administrator's filter, as on the way to a user's Home.
            --  An edit changes only a post that passed it.
            if not Replace_Canonical
              and then Content_Match (Config, Candidate)
            then
               Dasyure_Log.Info_XULF
                 (Context => "queue.federated",
                  Event   => "drop",
                  Reason  => "content-filter",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-5b0c7e92-3d14-4f6a-9e28-c1a7d40b86f5",
                  Extra   =>
                    Dasyure_Log.Field ("actor", Actor)
                    & Dasyure_Log.Field ("object-type", Kind)
                    & Dasyure_Log.Field ("object-id", ID)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "actor,object-type,object-id,retry");
               return Federated_Rejected;
            end if;

            Dasyure_Delete_Evidence.Probe
              (Config, ID, Existing, Evidence);
            Upsert_Action := Dasyure_Delete_Evidence_Helpers.Decide_Upsert
              (Evidence, Is_Create => not Replace_Canonical);
            if Upsert_Action = Dasyure_Delete_Evidence_Helpers.Retry_Upsert
            then
               return Federated_Retry;
            elsif Upsert_Action = Dasyure_Delete_Evidence_Helpers.Reject_Upsert
              or else
                (Evidence = Dasyure_Delete_Evidence.Evidence_Live
                 and then Expected_Author /= ""
                 and then Dasyure_Delete_Evidence.Owner_Of (Existing) /=
                   Expected_Author)
            then
               return Federated_Rejected;
            end if;

            if Replace_Canonical
              and then Dasyure_Delete_Evidence_Helpers.Preserve_Local_Canonical
                (Evidence,
                 Starts_With
                   (Dasyure_Delete_Evidence.Owner_Of (Existing),
                    To_String (Config.Baseurl) & "/"))
            then
               --  Internal status_update has already emitted authoritative
               --  views. A reflected network preview must neither replace
               --  full canonical content nor acquire a newer view revision.
               Dasyure_Log.Debug_XULF
                 (Context => "queue.federated",
                  Event => "canonical-preserved",
                  Reason => "network-update-of-local-owner",
                  File => "src/activitypub/dasyure_queue_worker.adb",
                  Line => 1,
                  Site => "xulf-6a5e9e72-47c1-4d36-bc56-e3eb08b66cda",
                  Extra => Dasyure_Log.Field ("actor", Actor)
                    & Dasyure_Log.Field ("activity-id", String_Field (Message, "id"))
                    & Dasyure_Log.Field ("activity-type", Activity_Type)
                    & Dasyure_Log.Field ("object-id", ID)
                    & Dasyure_Log.Field ("object-type", Kind)
                    & Dasyure_Log.Field
                        ("stored-owner", Dasyure_Delete_Evidence.Owner_Of (Existing))
                    & Dasyure_Log.Field ("timeline", "federated")
                    & Dasyure_Log.Field ("action", "preserve-local-canonical")
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "actor,activity-id,activity-type,object-id,object-type,"
                    & "stored-owner,timeline,action,retry");
               return Federated_Applied;
            end if;

            --  A replayed Create/Announce must project the authoritative
            --  canonical object already on disk.  The pushed/fetched payload
            --  is not an implicit Update: using it only for the view would
            --  make local_delivery diverge from canonical state and could
            --  revive stale content without replacing its evidence.
            if Dasyure_Delete_Evidence_Helpers.Use_Existing_Canonical
              (Evidence, Replace_Canonical)
            then
               Stored_Object := Existing;
            else
               Stored_Object :=
                 Dasyure_Remote_Emoji_Content.Import_Remote_Emoji_Tags
                   (Config, Candidate);
            end if;
            if (Replace_Canonical
                and then not Dasyure_Storage.Overwrite_Object
                  (Config, ID, Stored_Object))
              or else
                (not Replace_Canonical
                 and then not Dasyure_Storage.Object_Exists (Config, ID)
                 and then not Dasyure_Storage.Add_Object
                   (Config, ID, Stored_Object))
              or else
                --  A community's message is stored, so its thread opens,
                --  but it is not the federated timeline's: communities have
                --  their own timeline, for the readers who follow them.
                (Dasyure_Groups.Federation.Community_Of
                   (Dasyure_Group_Port.For_Reader (Config, Nobody),
                    Stored_Object, Announcer) = ""
                 and then not Publish_Federated)
            then
               return Federated_Retry;
            end if;

            if Announcer /= ""
              and then not Dasyure_Storage.Admire_Object
                (Config, ID, Announcer, False)
            then
               return Federated_Retry;
            end if;
            return Federated_Applied;
         end Store_Content;

         function Delete_Content (ID : String) return Federated_Store_Result is
            Empty : constant Dasyure_JSON.Value := Create_Object;
            Existing : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            Evidence : Dasyure_Delete_Evidence.Evidence_State;
            Delete_Action : Dasyure_Delete_Evidence_Helpers.Delete_Action;
            Owner : constant String := Verified_Key_ID;
         begin
            if ID = "" or else Owner = "" or else Actor /= Owner then
               return Federated_Rejected;
            end if;

            Dasyure_Delete_Evidence.Probe
              (Config, ID, Existing, Evidence);
            Delete_Action := Dasyure_Delete_Evidence_Helpers.Decide_Delete
              (Evidence,
               Owner_Matches =>
                 Dasyure_Delete_Evidence.Owner_Of (Existing) = Owner);
            if Delete_Action = Dasyure_Delete_Evidence_Helpers.Retry_Delete
            then
               return Federated_Retry;
            elsif Delete_Action = Dasyure_Delete_Evidence_Helpers.Reject_Delete
            then
               return Federated_Rejected;
            elsif Delete_Action =
              Dasyure_Delete_Evidence_Helpers.Write_Delete_Evidence
              and then not Dasyure_Delete_Evidence.Mark_Deleted
                (Config       => Config,
                 ID           => ID,
                 Existing     => Existing,
                 Owner        => Owner,
                 Deleted_At   =>
                   (if String_Field (Message, "published") /= ""
                    then String_Field (Message, "published")
                    else ISO_UTC_Now),
                 Mutation_Key => Parent_Order_Key)
            then
               return Federated_Retry;
            end if;
            if not Publish_Delete_View then
               return Federated_Applied;
            end if;
            if Dasyure_Queue_Publisher.Publish_Local_Delivery
              (Base            => To_String (Config.Basedir),
               UID             => "",
               Parent_Job_ID   => Parent_Job_ID,
               Timeline        => Dasyure_Local_Delivery.Federated_Timeline,
               Operation       => Dasyure_Local_Delivery.Delete_Operation,
               Entry_Key       => Parent_Order_Key,
               Mutation_Key    => Parent_Order_Key,
               Entry_ID        => ID,
               Object_ID       => ID,
               Revision        => "",
               Projection_Type => Dasyure_Local_Delivery.Status_Projection,
               Projection      => Empty)
            then
               return Federated_Applied;
            end if;
            return Federated_Retry;
         end Delete_Content;
      begin
         --  A delivery speaks only for whoever signed it.
         if Verified_Key_ID /= "" and then Actor /= Verified_Key_ID then
            return Federated_Rejected;
         elsif Activity_Type = "Create" then
            return Store_Content (Object, Expected_Author => Actor);
         elsif Activity_Type = "Update" then
            return Store_Content
              (Object, Expected_Author => Actor, Replace_Canonical => True);
         elsif Activity_Type = "Delete" then
            return Delete_Content (Object_ID (Object));
         elsif Activity_Type = "Announce" then
            declare
               Requested_ID : constant String := Object_ID (Object);
               Candidate : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
               Admin : Dasyure_Storage.User;
               Status : Integer := 0;
            begin
               if Requested_ID = ""
                 or else Dasyure_Groups.Federation.Is_Relayed_Activity
                   (Object_Type (Object))
               then
                  return Federated_Rejected;
               --  A carried copy is believed only when the booster's own
               --  server is the object's and its author's; else it is
               --  asked for where its id says it lives.
               elsif Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
                 and then Dasyure_ActivityPub_Helpers.Is_Post_Type
                   (Object_Type (Object))
                 and then Dasyure_Inbound_Signature_Helpers.Same_Origin
                   (Requested_ID, Actor)
                 and then Dasyure_Inbound_Signature_Helpers.Same_Origin
                   (Attributed_To (Object), Actor)
               then
                  Candidate := Object;
               elsif Dasyure_Storage.Get_Object
                 (Config, Requested_ID, Candidate)
               then
                  null;
               elsif not Dasyure_HTTP_Out_Helpers.Is_Safe_Remote_URL
                 (Requested_ID)
               then
                  --  An id we would never fetch, such as Bridgy's
                  --  bsky.brid.gy/convert/ap/at://...: refused now,
                  --  refused forever.  It was retried for half an hour,
                  --  two ERR lines a time; now the boost is let go.
                  Dasyure_Log.Info_XULF
                    (Context => "queue.worker",
                     Event   => "announce-skipped",
                     Reason  => "unfetchable-object",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-4a1f7c3e-9b26-4d58-a0e3-6c8d2f5b7e14",
                     Extra   =>
                       Dasyure_Log.Field ("actor", Actor)
                       & Dasyure_Log.Field ("object-id", Requested_ID)
                       & Dasyure_Log.Field ("retry", "false"));
                  return Federated_Rejected;
               elsif not Dasyure_Actor.Application_Signer (Config, Admin)
                 and then
                   (To_String (Config.Admin_Account) = ""
                    or else not Dasyure_Storage.Open_User
                      (Config, To_String (Config.Admin_Account), Admin))
               then
                  --  Asked on nobody's behalf: the Application signs, the
                  --  administrator only when it cannot.
                  return Federated_Retry;
               else
                  Status := Dasyure_S2S_HTTP.ActivityPub_Request
                    (Config, Admin, Requested_ID, Candidate);
                  --  Gone, or not shown to us: a server that refuses the
                  --  object now refuses it an hour from now too.
                  if Status in 401 | 403 | 404 | 410 then
                     return Federated_Rejected;
                  elsif Status < 200 or else Status > 299 then
                     return Federated_Retry;
                  end if;
               end if;

               if String_Field (Candidate, "type") = "Create" then
                  Candidate := Object_Field (Candidate, "object");
               end if;
               if not Dasyure_Inbound_Signature_Helpers.Same_Origin
                 (String_Field (Candidate, "id"), Requested_ID)
               then
                  return Federated_Rejected;
               end if;
               return Store_Content (Candidate, Actor);
            end;
         end if;
         return Federated_Rejected;
      end Store_Public_Federated;
   begin
      Outcome := Dasyure_Spool_Helpers.Job_Succeeded;
      if Dasyure_JSON.Kind (Item) /= Dasyure_JSON.Object_Value then
         Outcome := Dasyure_Spool_Helpers.Invalid_Job;
         return;
      end if;

      if Type_Name = "local_delivery" then
         declare
            Timeline_Name : constant String := String_Field (Item, "timeline");
            Target : Dasyure_Local_Delivery.Delivery_Target;
            Data : Dasyure_JSON.Value := Create_Object;
            Mutation : Dasyure_Local_Delivery.Timeline_Mutation;
            Decode_State : Dasyure_Local_Delivery.Decode_Status;
            Apply_State : Dasyure_Local_Delivery.Apply_Status :=
              Dasyure_Local_Delivery.Apply_Invalid_Mutation;

            procedure Copy_Field (Name : String) is
            begin
               if Dasyure_JSON.Has_Field (Item, Name) then
                  Dasyure_JSON.Set_Field (Data, Name, Dasyure_JSON.Value'(Dasyure_JSON.Get (
                    Item,
                    Name)));
               end if;
            end Copy_Field;

            procedure Recover_And_Apply is
               Records : Natural := 0;
               Recovery : Dasyure_Local_Delivery.Journal_Recovery_Status;
            begin
               Dasyure_Local_Delivery.Recover_Journal
                 (Target, Records, Recovery);
               if Recovery in
                 Dasyure_Local_Delivery.Journal_Recovery_Ready
                 | Dasyure_Local_Delivery.Journal_Recovery_Empty
               then
                  Dasyure_Local_Delivery.Apply
                    (Target, Mutation, Apply_State);
               elsif Recovery =
                 Dasyure_Local_Delivery.Journal_Recovery_Corrupt
                 or else Recovery =
                   Dasyure_Local_Delivery.Journal_Recovery_Bound_Exceeded
               then
                  Apply_State := Dasyure_Local_Delivery.Journal_Corrupt;
               else
                  Apply_State := Dasyure_Local_Delivery.Journal_IO_Error;
               end if;
            end Recover_And_Apply;
         begin
            if Timeline_Name = "federated" then
               Target := Dasyure_Local_Delivery.Federated_Target (Config);
            elsif Has_User and then Timeline_Name = "home" then
               Target := Dasyure_Local_Delivery.User_Target
                 (User, Dasyure_Local_Delivery.Home_Timeline);
            elsif Has_User and then Timeline_Name = "notifications" then
               Target := Dasyure_Local_Delivery.User_Target
                 (User, Dasyure_Local_Delivery.Notifications_Timeline);
            elsif Has_User and then Timeline_Name = "groups" then
               Target := Dasyure_Local_Delivery.User_Target
                 (User, Dasyure_Local_Delivery.Groups_Timeline);
            elsif Has_User and then Timeline_Name = "authored" then
               Target := Dasyure_Local_Delivery.User_Target
                 (User, Dasyure_Local_Delivery.Authored_Timeline);
            else
               --  A delivery to a timeline this release does not have
               --  stops in terminal; it must say so, or it vanishes.
               Dasyure_Log.Error_XULF
                 (Context => "local-delivery.worker", Event => "rejected",
                  Reason => "unknown-timeline",
                  File => "src/activitypub/dasyure_queue_worker.adb", Line => 1,
                  Site => "xulf-7d2e9b14-6a3f-4c58-b1e0-93f4a2c6d871",
                  Extra => Dasyure_Log.Field
                      ("timeline", (if Timeline_Name = "" then "n/a" else Timeline_Name))
                    & Dasyure_Log.Field ("has-user", Boolean'Image (Has_User))
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "timeline,has-user,retry");
               Outcome := Dasyure_Spool_Helpers.Invalid_Job;
               Count := Count + 1;
               return;
            end if;

            Copy_Field ("operation");
            Copy_Field ("timeline");
            Copy_Field ("entry_key");
            Copy_Field ("mutation_key");
            Copy_Field ("entry_id");
            Copy_Field ("object_id");
            Copy_Field ("revision");
            Copy_Field ("projection_kind");
            Copy_Field ("projection");
            Copy_Field ("counter");
            Copy_Field ("resolution");
            --  A mute is one reader's preference, so it is honoured
            --  where the reader is known and nowhere earlier: the
            --  payload arrives, is validated, and is simply not written
            --  into this timeline.  Another reader wants the same
            --  message, and gets it.
            --
            --  A block is not here -- that one refuses and severs, and
            --  validation stops it before it is ever expanded.
            if Has_User and then Muted_Author (User, Item) then
               Dasyure_Log.Debug_XULF
                 (Context => "local-delivery.mute",
                  Event   => "skipped",
                  Reason  => "reader-muted-author",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-4f1b62a7-08de-4c35-9b21-7ca50e6d3b84",
                  Extra   =>
                    Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("timeline", Timeline_Name)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "uid,timeline,retry");
               Outcome := Dasyure_Spool_Helpers.Job_Succeeded;
               return;
            end if;

            Dasyure_Local_Delivery.Decode_Mutation
              (Target, Data, Mutation, Decode_State);
            if Decode_State /= Dasyure_Local_Delivery.Decode_OK then
               Outcome :=
                 (if Decode_State =
                       Dasyure_Local_Delivery.Decode_Operational_Error
                  then Dasyure_Spool_Helpers.Transient_Error
                  else Dasyure_Spool_Helpers.Invalid_Job);
            else
               Dasyure_Local_Delivery.Apply
                 (Target, Mutation, Apply_State);
               if Apply_State =
                 Dasyure_Local_Delivery.Journal_Not_Recovered
               then
                  Recover_And_Apply;
               end if;

               case Apply_State is
                  when Dasyure_Local_Delivery.Mutation_Applied
                     | Dasyure_Local_Delivery.Mutation_Replayed
                     | Dasyure_Local_Delivery.Mutation_Stale =>
                     Outcome := Dasyure_Spool_Helpers.Job_Succeeded;
                  when Dasyure_Local_Delivery.Mutation_Conflict
                     | Dasyure_Local_Delivery.Apply_Invalid_Target
                     | Dasyure_Local_Delivery.Apply_Invalid_Mutation
                     | Dasyure_Local_Delivery.Journal_Corrupt
                     | Dasyure_Local_Delivery.Timeline_Corrupt =>
                     Outcome := Dasyure_Spool_Helpers.Invalid_Job;
                  when Dasyure_Local_Delivery.Journal_Not_Recovered
                     | Dasyure_Local_Delivery.Journal_IO_Error
                     | Dasyure_Local_Delivery.Timeline_IO_Error =>
                     Outcome := Dasyure_Spool_Helpers.Transient_Error;
               end case;
            end if;

            --  A mutation that did not land says which status stopped it:
            --  a retry as a warning, a quarantine as an error.
            declare
               Reason : constant String :=
                 (if Decode_State /= Dasyure_Local_Delivery.Decode_OK
                  then "decode-rejected"
                  elsif Outcome = Dasyure_Spool_Helpers.Job_Succeeded
                  then "mutation-durable"
                  elsif Outcome = Dasyure_Spool_Helpers.Transient_Error
                  then "mutation-retry"
                  else "mutation-quarantined");
               Extra : constant String :=
                 Dasyure_Log.Field ("timeline", Timeline_Name)
                 & Dasyure_Log.Field
                   ("uid", (if Has_User then To_String (User.UID) else "n/a"))
                 & Dasyure_Log.Field
                   ("decode-status",
                    Dasyure_Local_Delivery.Decode_Status'Image
                      (Decode_State))
                 & Dasyure_Log.Field
                   ("apply-status",
                    Dasyure_Local_Delivery.Apply_Status'Image (Apply_State))
                 & Dasyure_Log.Field
                   ("retry",
                    (if Outcome = Dasyure_Spool_Helpers.Transient_Error
                     then "true" else "false"));
               Required : constant String :=
                 "timeline,uid,decode-status,apply-status,retry";
            begin
               if Outcome = Dasyure_Spool_Helpers.Job_Succeeded then
                  Dasyure_Log.Debug_XULF
                    (Context => "local-delivery.worker",
                     Event   => "mutation-result",
                     Reason  => Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-a29f137a-34c0-46ad-a4b4-f917f4763a67",
                     Extra   => Extra,
                     Required_Fields => Required);
               elsif Outcome = Dasyure_Spool_Helpers.Transient_Error then
                  Dasyure_Log.Warn_XULF
                    (Context => "local-delivery.worker",
                     Event   => "mutation-result",
                     Reason  => Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-a29f137a-34c0-46ad-a4b4-f917f4763a67",
                     Extra   => Extra,
                     Required_Fields => Required);
               else
                  --  A quarantined mutation is a copy the reader never
                  --  gets: an error, not a warning.
                  Dasyure_Log.Error_XULF
                    (Context => "local-delivery.worker",
                     Event   => "mutation-result",
                     Reason  => Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-a29f137a-34c0-46ad-a4b4-f917f4763a67",
                     Extra   => Extra,
                     Required_Fields => Required);
               end if;
            end;
         end;

         Count := Count + 1;
         return;
      elsif Type_Name = "local_action" then
         declare
            Action_Name : constant String := String_Field (Item, "action");
            Timeline_Name : constant String := String_Field (Item, "timeline");
            Locality_Name : constant String := String_Field (Item, "locality");
            Days_Text : constant String := String_Field (Item, "days");
            UID_Text : constant String :=
              (if Has_User then To_String (User.UID) else "");
            Site : constant String :=
              "xulf-3b7a0e52-7d4c-4a96-9f21-8e6c1d5a2b70";
            package Entry_Maps is new
              Ada.Containers.Indefinite_Ordered_Maps (String, String);
            package ID_Sets is new
              Ada.Containers.Indefinite_Ordered_Sets (String);
            use type Dasyure_Local_Delivery.Notification_Clear_Status;
            use type Dasyure_Local_Delivery.Timeline_Kind;

            procedure Log_Result
              (Action, Reason : String; Retry, Error : Boolean)
            is
               Extra : constant String :=
                 Dasyure_Log.Field
                   ("action", (if Action = "" then "n/a" else Action))
                 & Dasyure_Log.Field
                   ("timeline",
                    (if Timeline_Name = "" then "n/a" else Timeline_Name))
                 & Dasyure_Log.Field
                   ("uid", (if UID_Text = "" then "n/a" else UID_Text))
                 & Dasyure_Log.Field
                   ("retry", (if Retry then "true" else "false"));
            begin
               if Error then
                  Dasyure_Log.Error_XULF
                    (Context => "local-action.worker",
                     Event   => "action-result",
                     Reason  => Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => Site,
                     Extra   => Extra,
                     Required_Fields =>
                       "action,timeline,uid,retry");
               elsif Retry then
                  Dasyure_Log.Warn_XULF
                    (Context => "local-action.worker",
                     Event   => "action-result",
                     Reason  => Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => Site,
                     Extra   => Extra,
                     Required_Fields =>
                       "action,timeline,uid,retry");
               else
                  Dasyure_Log.Debug_XULF
                    (Context => "local-action.worker",
                     Event   => "action-result",
                     Reason  => Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => Site,
                     Extra   => Extra,
                     Required_Fields =>
                       "action,timeline,uid,retry");
               end if;
            end Log_Result;

            function Parse_Days
              (Text : String; Value : out Positive) return Boolean
            is
               Total : Natural := 0;
            begin
               Value := 1;
               if Text'Length not in 1 .. 5
                 or else Text (Text'First) = '0'
               then
                  return False;
               end if;
               for Ch of Text loop
                  if Ch not in '0' .. '9' then
                     return False;
                  end if;
                  Total := Total * 10
                    + (Character'Pos (Ch) - Character'Pos ('0'));
               end loop;
               if Total not in 1 .. 36_500 then
                  return False;
               end if;
               Value := Positive (Total);
               return True;
            end Parse_Days;

            function Parse_Timeline
              (Name     : String;
               Timeline : out Dasyure_Local_Delivery.Timeline_Kind)
               return Boolean
            is
            begin
               if Name = "federated" then
                  Timeline := Dasyure_Local_Delivery.Federated_Timeline;
               elsif Name = "home" then
                  Timeline := Dasyure_Local_Delivery.Home_Timeline;
               elsif Name = "notifications" then
                  Timeline := Dasyure_Local_Delivery.Notifications_Timeline;
               elsif Name = "groups" then
                  Timeline := Dasyure_Local_Delivery.Groups_Timeline;
               elsif Name = "authored" then
                  Timeline := Dasyure_Local_Delivery.Authored_Timeline;
               else
                  Timeline := Dasyure_Local_Delivery.Federated_Timeline;
                  return False;
               end if;
               return True;
            end Parse_Timeline;

            function Resolve_Target
              (Timeline : Dasyure_Local_Delivery.Timeline_Kind;
               Target   : out Dasyure_Local_Delivery.Delivery_Target)
               return Boolean
            is
               use type Dasyure_Local_Delivery.Timeline_Kind;
            begin
               if Timeline = Dasyure_Local_Delivery.Federated_Timeline then
                  Target := Dasyure_Local_Delivery.Federated_Target (Config);
               elsif not Has_User then
                  return False;
               else
                  Target := Dasyure_Local_Delivery.User_Target
                    (User, Timeline);
               end if;
               return Dasyure_Local_Delivery.Is_Valid (Target);
            end Resolve_Target;
         begin
            if Action_Name = "clear_notifications" then
               if Timeline_Name /= "notifications" or else not Has_User then
                  Outcome := Dasyure_Spool_Helpers.Invalid_Job;
                  Log_Result (Action_Name, "invalid-clear-target", False, True);
               else
                  declare
                     Target : constant Dasyure_Local_Delivery.Delivery_Target :=
                       Dasyure_Local_Delivery.User_Target
                         (User, Dasyure_Local_Delivery.Notifications_Timeline);
                     Status : Dasyure_Local_Delivery.Notification_Clear_Status;
                  begin
                     Dasyure_Local_Delivery.Clear_Notifications (Target, Status);
                     case Status is
                        when Dasyure_Local_Delivery.Notifications_Cleared =>
                           Outcome := Dasyure_Spool_Helpers.Job_Succeeded;
                           Log_Result (Action_Name, "cleared", False, False);
                        when Dasyure_Local_Delivery.Notifications_Already_Clear =>
                           Outcome := Dasyure_Spool_Helpers.Job_Succeeded;
                           Log_Result (Action_Name, "already-clear", False, False);
                        when Dasyure_Local_Delivery.Notifications_Empty =>
                           Outcome := Dasyure_Spool_Helpers.Job_Succeeded;
                           Log_Result (Action_Name, "empty", False, False);
                        when Dasyure_Local_Delivery.Clear_Invalid_Target
                           | Dasyure_Local_Delivery.Clear_Corrupt =>
                           Outcome := Dasyure_Spool_Helpers.Invalid_Job;
                           Log_Result
                             (Action_Name,
                              (if Status =
                                 Dasyure_Local_Delivery.Clear_Invalid_Target
                               then "invalid-target"
                               else "timeline-corrupt"),
                              False, True);
                        when Dasyure_Local_Delivery.Clear_IO_Error =>
                           Outcome := Dasyure_Spool_Helpers.Transient_Error;
                           Log_Result (Action_Name, "io-error", True, False);
                     end case;
                  end;
               end if;
            elsif Action_Name = "retention" then
               declare
                  type Locality_Choice is
                    (Locality_All, Locality_Local, Locality_Remote);
                  Locality : Locality_Choice;
                  Timeline : Dasyure_Local_Delivery.Timeline_Kind;
                  Days     : Positive;
                  Target   : Dasyure_Local_Delivery.Delivery_Target;
                  Valid_Action : Boolean := True;
                  Expired : Entry_Maps.Map;
                  Objects : ID_Sets.Set;
                  Retry   : Boolean := False;
                  Scanned : Boolean := False;
               begin
                  if Locality_Name = "all" then
                     Locality := Locality_All;
                  elsif Locality_Name = "local" then
                     Locality := Locality_Local;
                  elsif Locality_Name = "remote" then
                     Locality := Locality_Remote;
                  else
                     Locality := Locality_All;
                     Valid_Action := False;
                  end if;
                  if Valid_Action
                    and then not Parse_Timeline (Timeline_Name, Timeline)
                  then
                     Valid_Action := False;
                  end if;
                  if Valid_Action
                    and then not Parse_Days (Days_Text, Days)
                  then
                     Valid_Action := False;
                  end if;
                  if Valid_Action
                    and then not Resolve_Target (Timeline, Target)
                  then
                     Valid_Action := False;
                  end if;

                  if not Valid_Action then
                     Outcome := Dasyure_Spool_Helpers.Invalid_Job;
                     Log_Result
                       (Action_Name, "invalid-retention-action", False, True);
                  else
                     --  An expired entry, as its name says: the earlier of
                     --  its post's date and its arrival is before the cutoff.
                     --  The scan owns the timeline, so it is done here and
                     --  not by the caller that asked for it.
                     declare
                        Cutoff : constant Ada.Calendar.Time :=
                          Ada.Calendar.Clock
                          - Duration (Days) * 86_400.0;

                        procedure Consider
                          (Entry_ID, Object_ID : String)
                        is
                           Is_Local : constant Boolean :=
                             Dasyure_Local_Purge_Publisher.Is_Config_Local_ID
                               (Config, Object_ID);
                           Match : constant Boolean :=
                             Object_ID /= ""
                             and then (case Locality is
                               when Locality_All => True,
                               when Locality_Local => Is_Local,
                               when Locality_Remote => not Is_Local);
                        begin
                           if Match then
                              Expired.Include
                                ((if Entry_ID = "" then Object_ID else Entry_ID),
                                 Object_ID);
                           end if;
                        end Consider;
                     begin
                        Dasyure_Local_Delivery.Scan_Expired
                          (Target, Cutoff, Consider'Access, Scanned);
                     exception
                        when others =>
                           Scanned := False;
                     end;
                     if not Scanned then
                        Retry := True;
                     end if;

                     for Position in Expired.Iterate loop
                        declare
                           Entry_ID  : constant String :=
                             Entry_Maps.Key (Position);
                           Object_ID : constant String :=
                             Entry_Maps.Element (Position);
                        begin
                           if Dasyure_Local_Purge_Publisher.Publish_Purge_Delete
                             (Config, UID_Text, Timeline, Object_ID, Entry_ID)
                           then
                              if Timeline =
                                Dasyure_Local_Delivery.Authored_Timeline
                                and then Object_ID /= ""
                              then
                                 Objects.Include (Object_ID);
                              end if;
                           else
                              Retry := True;
                           end if;
                        end;
                     end loop;

                     --  A locally-authored status is represented in several
                     --  views: the deletes for it go to the federated view,
                     --  Home and Groups too.
                     if Timeline =
                       Dasyure_Local_Delivery.Authored_Timeline
                       and then Has_User
                     then
                        for Object_ID of Objects loop
                           declare
                              procedure Propagate
                                (To_Timeline :
                                   Dasyure_Local_Delivery.Timeline_Kind;
                                 Target :
                                   Dasyure_Local_Delivery.Delivery_Target)
                              is
                              begin
                                 if not Dasyure_Local_Purge_Publisher
                                   .Publish_Purge_Delete
                                     (Config, UID_Text, To_Timeline,
                                      Object_ID)
                                 then
                                    Retry := True;
                                 end if;
                              end Propagate;
                           begin
                              Propagate
                                (Dasyure_Local_Delivery.Home_Timeline,
                                 Dasyure_Local_Delivery.User_Target
                                   (User,
                                    Dasyure_Local_Delivery.Home_Timeline));
                              Propagate
                                (Dasyure_Local_Delivery.Groups_Timeline,
                                 Dasyure_Local_Delivery.User_Target
                                   (User,
                                    Dasyure_Local_Delivery.Groups_Timeline));
                              Propagate
                                (Dasyure_Local_Delivery.Federated_Timeline,
                                 Dasyure_Local_Delivery.Federated_Target
                                   (Config));
                           end;
                        end loop;
                     end if;

                     if Retry then
                        Outcome := Dasyure_Spool_Helpers.Transient_Error;
                        Log_Result
                          (Action_Name,
                           (if not Scanned
                            then "retention-scan-incomplete"
                            else "retention-publish-failed"),
                           True, False);
                     else
                        Outcome := Dasyure_Spool_Helpers.Job_Succeeded;
                        Log_Result
                          (Action_Name, "retention-complete", False, False);
                     end if;
                  end if;
               end;
            else
               Outcome := Dasyure_Spool_Helpers.Invalid_Job;
               Log_Result (Action_Name, "unknown-action", False, True);
            end if;
         end;

         Count := Count + 1;
         return;
      elsif Type_Name = "message" and then Has_User then
         declare
            Current_Marker : constant String :=
              Dasyure_Local_Delivery_Emission_Helpers
                .Pending_Status_Update_Field;
            Marker_Present : constant Boolean :=
              Dasyure_Legacy_Fields.Has (Message, Current_Marker);
            Marker_Name : constant String :=
              (if Dasyure_JSON.Kind (Message) = Dasyure_JSON.Object_Value
                 and then not Dasyure_JSON.Has_Field (Message, Current_Marker)
               then Dasyure_Legacy_Fields.Legacy (Current_Marker)
               else Current_Marker);
            Marker : constant Dasyure_JSON.Value :=
              (if Marker_Present
               then Dasyure_JSON.Get (Message, Marker_Name)
               else Dasyure_JSON.Create_Null);
            Marker_Valid : constant Boolean :=
              Dasyure_JSON.Kind (Marker) = Dasyure_JSON.String_Value
              and then String'(Dasyure_JSON.Get (Marker)) =
                Dasyure_Local_Delivery_Emission_Helpers
                  .Pending_Status_Update_Value;
            Object : constant Dasyure_JSON.Value :=
              Object_Field (Message, "object");
            ID : constant String := Object_ID (Object);
            Action : constant
              Dasyure_Local_Delivery_Emission_Helpers
                .Pending_Status_Update_Action :=
                  Dasyure_Local_Delivery_Emission_Helpers
                    .Decide_Pending_Status_Update
                      (Field_Present           => Marker_Present,
                       Envelope_Is_Internal     =>
                         Envelope_Source =
                           Dasyure_Spool_Envelope_Helpers.Internal_Source,
                       Field_Value_Is_Valid    => Marker_Valid,
                       Activity_Is_Update      =>
                         String_Field (Message, "type") = "Update",
                       Activity_Actor_Is_Owner =>
                         String_Field (Message, "actor") =
                           To_String (User.Actor),
                       Activity_ID_Is_Local    =>
                         Is_Message_Mine (User, Object_ID (Message)),
                       Object_Is_Status        =>
                         Dasyure_ActivityPub_Helpers.Is_Post_Type (Object_Type (Object)),
                       Object_Is_Owned         =>
                         Attributed_To (Object) = To_String (User.Actor),
                       Object_ID_Is_Local      =>
                         Is_Message_Mine (User, ID));
            Prepared : Dasyure_JSON.Value := Copy_JSON (Message);
            OK : Boolean := False;
         begin
            if Action =
              Dasyure_Local_Delivery_Emission_Helpers
                .Reject_Pending_Status_Update
            then
               Outcome := Dasyure_Spool_Helpers.Invalid_Job;
               Dasyure_Log.Error_XULF
                 (Context => "queue.pending-status-update",
                  Event   => "rejected",
                  Reason  => "invalid-trusted-update-shape",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-4d249cc2-6fe3-4864-983e-6ff57957c883",
                  Extra   =>
                    Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field
                      ("activity-type", String_Field (Message, "type"))
                    & Dasyure_Log.Field ("activity-id", Object_ID (Message))
                    & Dasyure_Log.Field ("object-id", ID)
                    & Dasyure_Log.Field ("retry", "false"));
            elsif Action =
              Dasyure_Local_Delivery_Emission_Helpers
                .Apply_Pending_Status_Update
            then
               --  The producer persisted the complete Update before the HTTP
               --  request returned.  Apply canonical storage and every
               --  dependent projection inline, in this user FIFO position,
               --  before acknowledging the parent Message job.
               Dasyure_JSON.Unset_Field
                 (Prepared,
                  Dasyure_Local_Delivery_Emission_Helpers
                    .Pending_Status_Update_Field);
               Dasyure_JSON.Unset_Field
                 (Prepared,
                  Dasyure_Legacy_Fields.Legacy
                    (Dasyure_Local_Delivery_Emission_Helpers
                       .Pending_Status_Update_Field));

               if not Dasyure_Storage.Overwrite_Object
                 (Config, ID, Object)
               then
                  Outcome := Dasyure_Spool_Helpers.Transient_Error;
                  Dasyure_Log.Error_XULF
                    (Context => "queue.pending-status-update",
                     Event   => "deferred",
                     Reason  => "canonical-overwrite-failed",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Extra   =>
                       Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("activity-id", Object_ID (Message))
                       & Dasyure_Log.Field ("object-id", ID)
                       & Dasyure_Log.Field ("retry", "true"));
               else
                  begin
                     OK :=
                       Process_User_Message
                         (Config,
                          User,
                          Prepared,
                          Parent_Job_ID,
                          Parent_Order_Key,
                          False);

                     if not OK then
                        Outcome := Dasyure_Spool_Helpers.Transient_Error;
                     end if;

                     Dasyure_Log.Debug_XULF
                       (Context => "queue.pending-status-update",
                        Event   => (if OK then "applied" else "deferred"),
                        Reason  =>
                          (if OK then "ordered-inline-delivery-complete"
                           else "ordered-inline-delivery-failed"),
                        File    => "src/activitypub/dasyure_queue_worker.adb",
                        Line    => 1,
                        Site    =>
                          "xulf-ec3abea2-7ab8-495a-bb16-ab3ef57cae0d",
                        Extra   =>
                          Dasyure_Log.Field ("uid", To_String (User.UID))
                          & Dasyure_Log.Field
                            ("activity-id", Object_ID (Message))
                          & Dasyure_Log.Field ("object-id", ID)
                          & Dasyure_Log.Field
                            ("retry", (if OK then "false" else "true")),
                        Required_Fields =>
                          "uid,activity-id,object-id,retry");
                  end;
               end if;
            else
               OK := Process_User_Message
                 (Config,
                  User,
                  Message,
                  Parent_Job_ID,
                  Parent_Order_Key,
                  Envelope_Source =
                    Dasyure_Spool_Envelope_Helpers.Internal_Source);

               Dasyure_Log.Debug_XULF
                 (Context => "queue.message",
                  Event   => "result",
                  Reason  => "local-message-fanout",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-5c9096f5-50c3-43db-bf9a-823d60ce9603",
                  Extra   =>
                    Dasyure_Log.Field ("action", "fanout-local-message")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("actor", To_String (User.Actor))
                    & Dasyure_Log.Field
                      ("activity-type", String_Field (Message, "type"))
                    & Dasyure_Log.Field
                      ("activity-id", Object_ID (Message))
                    & Dasyure_Log.Field
                      ("object-id", Object_ID (Object))
                    & Dasyure_Log.Field
                      ("object-type", Object_Type (Object))
                    & Dasyure_Log.Field
                      ("fanout-ok", (if OK then "true" else "false"))
                    & Dasyure_Log.Field
                      ("retry", (if OK then "false" else "true")),
                  Required_Fields =>
                    "action,uid,actor,activity-type,activity-id,object-id,"
                    & "object-type,fanout-ok,retry");

               if not OK then
                  Outcome := Dasyure_Spool_Helpers.Transient_Error;
                  Dasyure_Log.Error_XULF
                    (Context => "queue.message",
                     Event   => "fanout-failed",
                     Reason  => "local-message-fanout-failed",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Extra   =>
                       Dasyure_Log.Field ("action", "fanout-local-message")
                       & Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("actor", To_String (User.Actor))
                       & Dasyure_Log.Field
                         ("activity-type", String_Field (Message, "type"))
                       & Dasyure_Log.Field
                         ("activity-id", Object_ID (Message))
                       & Dasyure_Log.Field ("retry", "true"));
               end if;
            end if;
         end;

         Count := Count + 1;
         return;
      elsif Type_Name = "actor_refresh" and then Has_User then
         declare
            Refresh_Actor : constant String := String_Field (Item, "actor");
            Actor_Object  : Dasyure_JSON.Value;
            Status : Integer;
         begin
            if Refresh_Actor = "" then
               Dasyure_Log.Debug_XULF
                 (Context => "queue.actor-refresh",
                  Event   => "skipped",
                  Reason  => "missing-actor",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 7665,
                  Site    => "xulf-d116c7e1-cb19-5c67-89f7-90f8bd51ce46",
                  Extra   =>
                    Dasyure_Log.Field ("action", "actor-refresh")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "action,uid,retry");
            elsif Dasyure_Storage.Actor_Failure
              (Config, Refresh_Actor, 0) = -1
            then
               Dasyure_Log.Debug_XULF
                 (Context => "queue.actor-refresh",
                  Event   => "skipped",
                  Reason  => "actor-marked-broken",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 7677,
                  Site    => "xulf-4ec6bdf7-b7de-569f-9f13-2dec673b74c5",
                  Extra   =>
                    Dasyure_Log.Field ("action", "actor-refresh")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("actor", Refresh_Actor)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "action,uid,actor,retry");
            --  A placeholder is never fresh: it is there because the real
            --  actor was never fetched, and this is what fetches it.
            --  An actor fetched for a key has no counts yet: they are
            --  what this refresh is for, however fresh the actor.
            elsif Dasyure_Storage.Object_Age_Seconds
              (Config, Refresh_Actor) < 3600.0
              and then not Dasyure_Storage.Is_Placeholder_Actor
                (Config, Refresh_Actor)
              and then Cached_Actor_Has_Counts (Config, Refresh_Actor)
            then
               Dasyure_Log.Debug_XULF
                 (Context => "queue.actor-refresh",
                  Event   => "skipped",
                  Reason  => "actor-cache-fresh",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 7690,
                  Site    => "xulf-cd918788-10ef-55d7-8f21-306c66daf67e",
                  Extra   =>
                    Dasyure_Log.Field ("action", "actor-refresh")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("actor", Refresh_Actor)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "action,uid,actor,retry");
            else
               Status := Dasyure_S2S_HTTP.ActivityPub_Request
                 (Config, User, Refresh_Actor, Actor_Object);

               if Status >= 200 and then Status <= 299 then
                  Actor_Object :=
                    Dasyure_S2S_HTTP.Actor_Get_Collections
                      (Config, User, Actor_Object, Throttle => True);
                  --  Asked and not had (a hidden collection, a timeout):
                  --  marked, so the hour's freshness holds for it too.
                  if Kind (Actor_Object) = Object_Value
                    and then not Has_Field (Actor_Object, "followers_count")
                  then
                     Set_Field (Actor_Object, "instance_counts_asked", True);
                  end if;

                  if not Dasyure_Storage.Overwrite_Object
                    (Config, Refresh_Actor, Actor_Object)
                  then
                     Outcome := Dasyure_Spool_Helpers.Transient_Error;
                     Dasyure_Log.Error_XULF
                       (Context => "queue.actor-refresh",
                        Event   => "overwrite-failed",
                        Reason  => "actor-overwrite-failed",
                        File    => "src/activitypub/dasyure_queue_worker.adb",
                        Line    => 7711,
                        Extra   =>
                          Dasyure_Log.Field ("action", "actor-refresh")
                          & Dasyure_Log.Field
                            ("uid", To_String (User.UID))
                          & Dasyure_Log.Field ("actor", Refresh_Actor)
                          & Dasyure_Log.Field ("status", Status)
                          & Dasyure_Log.Field ("retry", "true"));
                  end if;

                  declare
                     Ignored_Actor : constant Integer :=
                       Dasyure_Storage.Actor_Failure
                         (Config, Refresh_Actor, 2);
                  begin
                     null;
                  end;

                  Dasyure_Log.Debug_XULF
                    (Context => "queue.actor-refresh",
                     Event   => "updated",
                     Reason  => "actor-refresh-success",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 7728,
                     Site    => "xulf-7268578f-0ccd-56fb-aa14-4afc14108bb7",
                     Extra   =>
                       Dasyure_Log.Field ("action", "actor-refresh")
                       & Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("actor", Refresh_Actor)
                       & Dasyure_Log.Field ("status", Status)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields => "action,uid,actor,status,retry");
               else
                  Dasyure_Log.Warn_XULF
                    (Context => "queue.actor-refresh",
                     Event   => "failed",
                     Reason  => "actor-fetch-status",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 7738,
                     Site    => "xulf-f87c2a48-453c-5e81-8b6d-7199da3cd763",
                     Extra   =>
                       Dasyure_Log.Field ("action", "actor-refresh")
                       & Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("actor", Refresh_Actor)
                       & Dasyure_Log.Field ("status", Status)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields => "action,uid,actor,status,retry");

                  if Status = 404 or else Status = 410 then
                     Outcome := Dasyure_Spool_Helpers.Permanent_Error;
                     declare
                        Ignored_Actor : constant Integer :=
                          Dasyure_Storage.Actor_Failure
                            (Config, Refresh_Actor, 1);
                     begin
                        null;
                     end;
                  else
                     --  A server that refuses to show us the actor, or does
                     --  not answer, is asked again by the next refresh --
                     --  the next key fetch, or the actor grown stale (36
                     --  hours after the touch below) -- so this one stops.
                     --  Retried, an unreachable host was asked eleven times
                     --  in five hours and ended in quarantine
                     --  at ERR, for a peer that was simply down.
                     Outcome := Dasyure_Spool_Helpers.Permanent_Error;
                     declare
                        Ignored_Actor : constant Integer :=
                          Dasyure_Storage.Actor_Failure
                            (Config, Refresh_Actor, 2);
                        Ignored_Touch : constant Boolean :=
                          Dasyure_Storage.Object_Touch
                            (Config, Refresh_Actor);
                     begin
                        null;
                     end;
                  end if;
               end if;
            end if;

            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "object_request" and then Has_User then
         declare
            Target : constant String :=
              (if String_Field (Item, "message") /= ""
               then String_Field (Item, "message")
               else String_Field (Item, "object"));
            Data : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            Status : Integer := 0;
            Deliver_Home : constant Boolean := Boolean_Field (Item, "deliver_home");
            Initial_Object : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            Initial_Evidence : Dasyure_Delete_Evidence.Evidence_State :=
              Dasyure_Delete_Evidence.Evidence_Absent;
            Initial_Action : Dasyure_Delete_Evidence_Helpers.Upsert_Action;
            --  Why the job was found invalid: the quarantine line says
            --  only that it was.
            Why : Unbounded_String;

            function Invalid (Cause : String)
              return Dasyure_Spool_Helpers.Job_Result is
            begin
               Why := To_Unbounded_String (Cause);
               return Dasyure_Spool_Helpers.Invalid_Job;
            end Invalid;

            --  Why the job is tried again later: the deferred line in the
            --  queue says only that it is.
            Why_Retry : Unbounded_String;

            function Retry (Cause : String)
              return Dasyure_Spool_Helpers.Job_Result is
            begin
               Why_Retry := To_Unbounded_String (Cause);
               return Dasyure_Spool_Helpers.Transient_Error;
            end Retry;

            --  The remote answered, with an object we do not keep: that is
            --  its content, not a fault of ours -- a stop at WARN, not a
            --  quarantine at ERR.
            function Refused (Cause : String)
              return Dasyure_Spool_Helpers.Job_Result is
            begin
               Why := To_Unbounded_String (Cause);
               return Dasyure_Spool_Helpers.Permanent_Error;
            end Refused;

            --  "" when the fetched content may be kept, else why not.
            function Content_Fault return String is
              (if Dasyure_JSON.Kind (Data) /= Dasyure_JSON.Object_Value
               then "content-not-object"
               elsif Object_ID (Data) /= Target then "content-id-differs"
               elsif not Dasyure_ActivityPub_Helpers.Is_Post_Type
                 (Object_Type (Data))
               then "content-type-" & Object_Type (Data)
               elsif not Dasyure_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                 (Attributed_To (Data))
               then "content-author-unsafe"
               elsif not Dasyure_Delete_Evidence.Owner_Speaks_For (Data)
               then "content-author-of-another-origin"
               else "");

            function Content_Is_Valid return Boolean is (Content_Fault = "");

            function Publish_Requested_Home
              return Dasyure_Spool_Helpers.Job_Result
            is
               package Policy renames Dasyure_Requested_Content_Helpers;
               use type Policy.Delivery_Action;
               Valid : constant Boolean := Content_Is_Valid;
               Projection : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
               Action : Policy.Delivery_Action;
            begin
               if Deliver_Home and then Valid then
                  Projection := Dasyure_Status_Projection.Timeline.For_Timeline
                    (Config, User, Data);
               end if;
               Action := Policy.Decide
                 (Deliver_Home, Valid, Dasyure_JSON.Kind (Projection) = Dasyure_JSON.Object_Value);
               Dasyure_Log.Debug_XULF
                 (Context => "queue.object-request",
                  Event => "local-delivery-decision",
                  Reason => "explicit-import-home-policy",
                  File => "src/activitypub/dasyure_queue_worker.adb",
                  Line => 1,
                  Site => "xulf-4adfa2a3-8cc8-4d6e-925e-bfe398ca82e6",
                  Extra =>
                    Dasyure_Log.Field ("action", Action'Image)
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("object-id", Target)
                    & Dasyure_Log.Field ("deliver-home", Boolean'Image (Deliver_Home))
                    & Dasyure_Log.Field ("content-valid", Boolean'Image (Valid))
                    & Dasyure_Log.Field ("parent-logical-id", Parent_Job_ID)
                    & Dasyure_Log.Field ("parent-order", Parent_Order_Key)
                    & Dasyure_Log.Field
                      ("retry", Boolean'Image (Action = Policy.Retry_Projection)),
                  Required_Fields => "action,uid,object-id,deliver-home,content-valid,"
                    & "parent-logical-id,parent-order,retry");
               case Action is
                  when Policy.Refresh_Only =>
                     return Dasyure_Spool_Helpers.Job_Succeeded;
                  when Policy.Reject_Content =>
                     return
                       (if Content_Fault /= "" then Refused (Content_Fault)
                        else Invalid ("projection-rejected"));
                  when Policy.Retry_Projection =>
                     return Retry ("home-projection-not-ready");
                  when Policy.Publish_Home =>
                     null;
               end case;
               declare
                  Current : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
                  Evidence : Dasyure_Delete_Evidence.Evidence_State;
               begin
                  Dasyure_Delete_Evidence.Probe
                    (Config, Target, Current, Evidence);
                  if Evidence =
                    Dasyure_Delete_Evidence.Evidence_Lookup_Error
                    or else Evidence = Dasyure_Delete_Evidence.Evidence_Absent
                  then
                     return Retry ("home-object-not-found");
                  elsif Evidence =
                    Dasyure_Delete_Evidence.Evidence_Deleted
                  then
                     return Invalid ("home-object-deleted");
                  elsif Dasyure_Delete_Evidence.Owner_Of (Current) /=
                    Attributed_To (Data)
                  then
                     return Invalid ("home-owner-differs");
                  end if;
               end;
               if Dasyure_Queue_Publisher.Publish_Local_Delivery
                 (Base => To_String (Config.Basedir), UID => To_String (User.UID),
                  Parent_Job_ID => Parent_Job_ID,
                  Timeline => Dasyure_Local_Delivery.Home_Timeline,
                  Operation => Dasyure_Local_Delivery.Upsert_Operation,
                  Entry_Key => Parent_Order_Key, Mutation_Key => Parent_Order_Key,
                  Entry_ID => Target, Object_ID => Target,
                  Revision => Dasyure_Status_Projection.Revision (Projection),
                  Projection_Type => Dasyure_Local_Delivery.Status_Projection,
                  Projection => Projection)
               then
                  return Dasyure_Spool_Helpers.Job_Succeeded;
               end if;
               return Retry ("home-publish-failed");
            end Publish_Requested_Home;

            function Admit_Fetched_Content
              return Dasyure_Spool_Helpers.Job_Result
            is
               Current : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
               Evidence : Dasyure_Delete_Evidence.Evidence_State;
               Action : Dasyure_Delete_Evidence_Helpers.Upsert_Action;
               Initial_Owner : constant String :=
                 Dasyure_Delete_Evidence.Owner_Of (Initial_Object);
               Fetched_Owner : constant String := Attributed_To (Data);
            begin
               if not Content_Is_Valid then
                  return Refused (Content_Fault);
               end if;

               --  The network fetch is an asynchronous boundary.  Probe
               --  again immediately before canonical storage so a Delete
               --  which won the race remains authoritative.
               Dasyure_Delete_Evidence.Probe
                 (Config, Target, Current, Evidence);
               Action := Dasyure_Delete_Evidence_Helpers.Decide_Upsert
                 (Evidence,
                  Is_Create =>
                    Initial_Evidence =
                      Dasyure_Delete_Evidence.Evidence_Absent);
               if Action = Dasyure_Delete_Evidence_Helpers.Retry_Upsert then
                  return Retry ("delete-evidence-unknown-before-store");
               elsif Action =
                 Dasyure_Delete_Evidence_Helpers.Reject_Upsert
               then
                  return Invalid ("deleted-before-store");
               elsif Evidence = Dasyure_Delete_Evidence.Evidence_Live then
                  if Dasyure_Delete_Evidence.Owner_Of (Current) /=
                    Fetched_Owner
                  then
                     return Invalid ("stored-owner-differs");
                  elsif Initial_Evidence =
                    Dasyure_Delete_Evidence.Evidence_Absent
                  then
                     --  Another worker stored the object while this process
                     --  fetched it.  Keep that canonical winner.
                     Data := Current;
                  elsif Initial_Owner = "" or else Initial_Owner /= Fetched_Owner
                  then
                     return Invalid ("first-owner-differs");
                  elsif Dasyure_Delete_Evidence_Helpers.Preserve_Local_Canonical
                    (Evidence,
                     Starts_With
                       (Dasyure_Delete_Evidence.Owner_Of (Current),
                        To_String (Config.Baseurl) & "/"))
                  then
                     Data := Current;
                  elsif not Dasyure_Storage.Overwrite_Object
                    (Config, Target, Data)
                  then
                     return Retry ("object-overwrite-failed");
                  end if;
               elsif Initial_Evidence =
                 Dasyure_Delete_Evidence.Evidence_Live
               then
                  --  A previously live canonical disappeared without durable
                  --  delete evidence.  Retrying is safer than recreating it.
                  return Retry ("stored-object-vanished");
               elsif not Dasyure_Storage.Add_Object (Config, Target, Data)
               then
                  return Retry ("object-store-failed");
               end if;

               return Publish_Requested_Home;
            end Admit_Fetched_Content;
         begin
            if Target = "" then
               Outcome := Dasyure_Spool_Helpers.Invalid_Job;
               Dasyure_Log.Debug_XULF
                 (Context => "queue.object-request",
                  Event   => "skipped",
                  Reason  => "missing-object",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 7788,
                  Site    => "xulf-bb48626e-458b-5e80-a024-9563652530e2",
                  Extra   =>
                    Dasyure_Log.Field ("action", "object-request")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "action,uid,retry");
            else
               Dasyure_Delete_Evidence.Probe
                 (Config, Target, Initial_Object, Initial_Evidence);
               Initial_Action := Dasyure_Delete_Evidence_Helpers.Decide_Upsert
                 (Initial_Evidence,
                  Is_Create =>
                    Initial_Evidence =
                      Dasyure_Delete_Evidence.Evidence_Absent);

               if Initial_Action =
                 Dasyure_Delete_Evidence_Helpers.Retry_Upsert
               then
                  Outcome := Retry ("delete-evidence-unknown-before-fetch");
               elsif Initial_Action =
                 Dasyure_Delete_Evidence_Helpers.Reject_Upsert
               then
                  Outcome := Invalid ("deleted-before-fetch");
               elsif (Deliver_Home
                      or else Dasyure_Delete_Evidence_Helpers.Preserve_Local_Canonical
                        (Initial_Evidence,
                         Starts_With
                           (Dasyure_Delete_Evidence.Owner_Of (Initial_Object),
                            To_String (Config.Baseurl) & "/")))
                 and then Initial_Evidence =
                   Dasyure_Delete_Evidence.Evidence_Live
               then
                  Data := Initial_Object;
                  Status := 200;
                  Outcome := Publish_Requested_Home;
               else
                  declare
                     Garbage : Boolean;
                  begin
                     Status := Dasyure_S2S_HTTP.ActivityPub_Request
                       (Config, User, Target, Data, Garbage);
                     --  An object a remote pointed us to: whether its
                     --  server answered with ActivityPub counts for it.
                     Dasyure_Protocol_Health.Note_Fetch
                       (Target, Status, Garbage);
                  end;
                  if Status >= 200 and then Status <= 299 then
                     Outcome := Admit_Fetched_Content;
                  else
                     --  Refused or gone is an answer, as for a boost:
                     --  asking again for hours does not change it.
                     Outcome :=
                       (if Status in 401 | 403 | 404 | 410
                        then Dasyure_Spool_Helpers.Permanent_Error
                        elsif Status = 0 then Retry ("fetch-no-answer")
                        else Dasyure_Spool_Helpers.Transient_Error);
                  end if;
               end if;

               if Status >= 200 and then Status <= 299 then
                  Dasyure_Log.Debug_XULF
                    (Context => "queue.object-request",
                     Event   =>
                       (if Outcome = Dasyure_Spool_Helpers.Job_Succeeded
                        then "updated"
                        elsif Outcome = Dasyure_Spool_Helpers.Invalid_Job
                          or else Length (Why) > 0
                        then "rejected"
                        else "deferred"),
                     Reason  =>
                       (if Outcome = Dasyure_Spool_Helpers.Job_Succeeded
                        then "object-request-success"
                        elsif Outcome = Dasyure_Spool_Helpers.Invalid_Job
                          or else Length (Why) > 0
                        then "invalid-requested-content"
                        else "local-delivery-not-durable"),
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 7817,
                     Site    => "xulf-1b545ed5-c408-57e4-b643-0ede8291704f",
                     Extra   =>
                       Dasyure_Log.Field ("action", "object-request")
                       & Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("object-id", Target)
                       & Dasyure_Log.Field ("status", Status)
                       & Dasyure_Log.Field
                         ("retry",
                          Boolean'Image
                            (Outcome =
                               Dasyure_Spool_Helpers.Transient_Error)),
                     Required_Fields => "action,uid,object-id,status,retry");
               elsif Status /= 0 then
                  --  The only line that says which object and why: an
                  --  exhausted job names neither.
                  Dasyure_Log.Warn_XULF
                    (Context => "queue.object-request",
                     Event   => "failed",
                     Reason  => "object-fetch-status",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 7827,
                     Site    => "xulf-7eb98da1-2ba9-56ac-84f4-0f8d2d80b33c",
                     Extra   =>
                       Dasyure_Log.Field ("action", "object-request")
                       & Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("object-id", Target)
                       & Dasyure_Log.Field ("status", Status)
                       & Dasyure_Log.Field
                         ("retry",
                          (if Outcome = Dasyure_Spool_Helpers.Transient_Error
                           then "true" else "false")),
                     Required_Fields => "action,uid,object-id,status,retry");
               end if;
               --  A remote's object we keep out says which and why; the
               --  quarantine line that follows names neither.
               if Length (Why) > 0 then
                  Dasyure_Log.Warn_XULF
                    (Context => "queue.object-request",
                     Event   => "rejected",
                     Reason  => To_String (Why),
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-6d2a9f41-8c3e-4b57-a1d0-3e9c7b5f2a84",
                     Extra   =>
                       Dasyure_Log.Field ("action", "object-request")
                       & Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("object-id", Target)
                       & Dasyure_Log.Field ("status", Status)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields => "action,uid,object-id,status,retry");
               end if;
               --  A job tried again later says which object and why; the
               --  deferred line that follows names only the object.
               if Length (Why_Retry) > 0 then
                  Dasyure_Log.Warn_XULF
                    (Context => "queue.object-request",
                     Event   => "deferred",
                     Reason  => To_String (Why_Retry),
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-3f8c1d27-9b4e-4a62-b5d0-7e21c6a94f13",
                     Extra   =>
                       Dasyure_Log.Field ("action", "object-request")
                       & Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("object-id", Target)
                       & Dasyure_Log.Field ("status", Status)
                       & Dasyure_Log.Field ("retry", "true"),
                     Required_Fields => "action,uid,object-id,status,retry");
               end if;
            end if;

            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "close_question" and then Has_User then
         if not Update_Question
           (Config, User, String_Field (Item, "message"),
            Parent_Job_ID, Parent_Order_Key)
         then
            Outcome := Dasyure_Spool_Helpers.Transient_Error;
            Dasyure_Log.Debug_XULF
              (Context => "queue.question",
               Event   => "close-failed",
               Reason  => "close-question-update-failed",
               File    => "src/activitypub/dasyure_queue_worker.adb",
               Line    => 7850,
               Site    => "xulf-cc2aa6bf-70f3-542e-9672-e31a6c58d3ef",
               Extra   =>
                 Dasyure_Log.Field ("action", "close-question")
                 & Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field
                   ("object-id", String_Field (Item, "message"))
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "action,uid,object-id,retry");
         end if;

         Count := Count + 1;
         return;
      elsif Type_Name = "scheduled" and then Has_User then
         declare
            use type Dasyure_FS_Helpers.Path_Probe_Status;
            use Dasyure_Queue_Worker_Helpers;
            ID : constant String := String_Field (Item, "message");
            Object : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            Schedule_State : constant Dasyure_FS_Helpers.Path_Probe_Status :=
              (if ID = "" then Dasyure_FS_Helpers.Probe_Indeterminate
               else Dasyure_Storage.Probe_Scheduled_Object (User, ID));
            Canonical_Read : constant Boolean :=
              Schedule_State = Dasyure_FS_Helpers.Probe_Present
              and then Dasyure_Storage.Get_Object (Config, ID, Object);
            Action : constant Scheduled_Content_Action :=
              Decide_Scheduled_Content
                (Has_Object_ID => ID /= "",
                 Schedule_State => Schedule_State,
                 Canonical_Read => Canonical_Read,
                 Owned_Status =>
                   Dasyure_ActivityPub_Helpers.Is_Post_Type (Object_Type (Object))
                   and then Attributed_To (Object) = To_String (User.Actor)
                   and then Is_Message_Mine (User, ID));
         begin
            case Action is
               when Reject_Scheduled_Content =>
                  Outcome := Dasyure_Spool_Helpers.Invalid_Job;
               when Acknowledge_Cancelled_Content =>
                  Outcome := Dasyure_Spool_Helpers.Job_Succeeded;
               when Retry_Scheduled_Content =>
                  Outcome := Dasyure_Spool_Helpers.Transient_Error;
               when Deliver_Scheduled_Content =>
                  --  Complete the content effects at this FIFO position.
                  --  Creating a later Message child lets a queued
                  --  Delete run before the older scheduled publication.
                  if not Process_User_Message
                    (Config, User, Msg_Create (User, Object),
                     Parent_Job_ID, Parent_Order_Key, False)
                  then
                     Outcome := Dasyure_Spool_Helpers.Transient_Error;
                  end if;
                  if Outcome = Dasyure_Spool_Helpers.Job_Succeeded
                    and then not Dasyure_Storage.Delete_Scheduled_Object
                      (User, ID)
                  then
                     Outcome := Dasyure_Spool_Helpers.Transient_Error;
                  end if;
            end case;
            Dasyure_Log.Debug_XULF
              (Context => "queue.scheduled",
               Event => "result",
               Reason => Scheduled_Content_Action'Image (Action),
               File => "src/activitypub/dasyure_queue_worker.adb",
               Line => 1,
               Site => "xulf-3af6c6e4-1fbe-4d62-a2d0-e970b9c8e82d",
               Extra => Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("object-id", ID)
                 & Dasyure_Log.Field ("parent-id", Parent_Job_ID)
                 & Dasyure_Log.Field ("order-key", Parent_Order_Key)
                 & Dasyure_Log.Field
                   ("schedule-state",
                    Dasyure_FS_Helpers.Path_Probe_Status'Image (Schedule_State))
                 & Dasyure_Log.Field
                   ("outcome", Dasyure_Spool_Helpers.Job_Result'Image (Outcome))
                 & Dasyure_Log.Field
                   ("retry",
                    (if Outcome = Dasyure_Spool_Helpers.Transient_Error
                     then "true" else "false")),
               Required_Fields =>
                 "uid,object-id,parent-id,order-key,schedule-state,outcome,retry");
            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "verify_links" and then Has_User then
         if not Dasyure_Queue_Webmention.Verify_Links (User) then
            Outcome := Dasyure_Spool_Helpers.Transient_Error;
            Dasyure_Log.Debug_XULF
              (Context => "queue.verify-links",
               Event   => "update-failed",
               Reason  => "verify-links-failed",
               File    => "src/activitypub/dasyure_queue_worker.adb",
               Line    => 7865,
               Site    => "xulf-3e72e925-0c38-57a9-9103-4fdcce36f349",
               Extra   =>
                 Dasyure_Log.Field ("action", "verify-links")
                 & Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("actor", To_String (User.Actor))
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "action,uid,actor,retry");
         end if;

         Count := Count + 1;
         return;
      elsif Type_Name = "notify_webhook"
        or else Type_Name = "email"
        or else Type_Name = "ntfy"
      then
         --  The external notification channels are gone; a job of theirs
         --  still on disk goes to terminal unsent.
         Dasyure_Log.Info_XULF
           (Context => "queue.worker",
            Event   => "dropped",
            Reason  => "notification-channel-removed",
            File    => "src/activitypub/dasyure_queue_worker.adb",
            Line    => 1,
            Site    => "xulf-e059471f-3502-4978-8616-38f0adb38b5a",
            Extra   =>
              Dasyure_Log.Field ("type", Type_Name)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "type,retry");
         Outcome := Dasyure_Spool_Helpers.Permanent_Error;
         Count := Count + 1;
         return;
      elsif Type_Name = "collect_outbox" and then Has_User then
         if not Collect_Outbox
           (Config, User, String_Field (Item, "message"),
            Parent_Job_ID, Parent_Order_Key)
         then
            Outcome := Dasyure_Spool_Helpers.Transient_Error;
         end if;
         Count := Count + 1;
         return;
      elsif Type_Name = "account_import" and then Has_User then
         if Dasyure_Account_Lists.Import_Line
           (Config, User,
            Operation => String_Field (Item, "operation"),
            Account   => String_Field (Item, "account"),
            Batch     => String_Field (Item, "batch"))
           = Dasyure_Account_Lists.Retry
         then
            Outcome := Dasyure_Spool_Helpers.Transient_Error;
         end if;
         Count := Count + 1;
         return;
      elsif Type_Name = "collect_replies" and then Has_User then
         if not Dasyure_Thread_Backfill.Collect
           (Config, User, String_Field (Item, "message"))
         then
            Outcome := Dasyure_Spool_Helpers.Transient_Error;
         end if;
         Count := Count + 1;
         return;
      elsif Type_Name = "webmention" then
         declare
            Source  : constant String := String_Field (Message, "id");
            Content : constant String := String_Field (Message, "content");
         begin
            Dasyure_Queue_Webmention.Process (Source, Content);

            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "rss_hashtag_poll" then
         RSS_Poll_Hashtags (Config);

         Count := Count + 1;
         return;
      elsif Type_Name = "purge" then
         --  Not run here: a job of a spool state must not hold the state
         --  for the minutes a purge takes.  Asked of the maintenance
         --  task, and done.
         Dasyure_Maintenance.Request_Purge (Config);
         Dasyure_Log.Info_XULF
           (Context => "queue.maintenance",
            Event   => "requested",
            Reason  => "purge-handed-to-maintenance",
            File    => "src/activitypub/dasyure_queue_worker.adb",
            Line    => 8193,
            Extra   =>
              Dasyure_Log.Field ("action", "purge")
              & Dasyure_Log.Field ("retry", "false"));
         Count := Count + 1;
         return;
      elsif Type_Name = "fsck" then
         Dasyure_Log.Info_XULF
           (Context => "queue.maintenance",
            Event   => "started",
            Reason  => "fsck-start",
            File    => "src/activitypub/dasyure_queue_worker.adb",
            Line    => 8202,
            Extra   =>
              Dasyure_Log.Field ("action", "fsck")
              & Dasyure_Log.Field ("basedir", To_String (Config.Basedir))
              & Dasyure_Log.Field ("retry", "false"));
         if not Dasyure_Storage.Data_Fsck (Config) then
            Outcome := Dasyure_Spool_Helpers.Transient_Error;
            Dasyure_Log.Error_XULF
              (Context => "queue.maintenance",
               Event   => "failed",
               Reason  => "fsck-failed",
               File    => "src/activitypub/dasyure_queue_worker.adb",
               Line    => 8204,
               Extra   =>
                 Dasyure_Log.Field ("action", "fsck")
                 & Dasyure_Log.Field ("basedir", To_String (Config.Basedir))
                 & Dasyure_Log.Field ("retry", "true"));
         end if;
         Dasyure_Log.Info_XULF
           (Context => "queue.maintenance",
            Event   => "finished",
            Reason  => "fsck-end",
            File    => "src/activitypub/dasyure_queue_worker.adb",
            Line    => 8206,
            Extra   =>
              Dasyure_Log.Field ("action", "fsck")
              & Dasyure_Log.Field ("basedir", To_String (Config.Basedir))
              & Dasyure_Log.Field ("retry", "false"));

         Count := Count + 1;
         return;
      elsif Type_Name = "instance_policy_probe" then
         declare
            Remote_Host : constant String := String_Field (Message, "host");
         begin
            if not Dasyure_Instance_Policy_Helpers.Valid_Probe_Host
              (Remote_Host)
            then
               Outcome := Dasyure_Spool_Helpers.Invalid_Job;
            elsif not Dasyure_Instance_Policy_Probe.Process
              (Config, Remote_Host)
            then
               Outcome := Dasyure_Spool_Helpers.Transient_Error;
            end if;

            Dasyure_Log.Debug_XULF
              (Context => "queue.instance-policy",
               Event   => "probe-job-processed",
               Reason  =>
                 (if Outcome = Dasyure_Spool_Helpers.Job_Succeeded
                  then "probe-complete"
                  elsif Outcome = Dasyure_Spool_Helpers.Invalid_Job
                  then "invalid-probe-job"
                  else "probe-retry-required"),
               File    => "src/activitypub/dasyure_queue_worker.adb",
               Line    => 1,
               Site    => "xulf-c8a909ea-635e-4417-84b2-e4f51a5bc4d1",
               Extra   =>
                 Dasyure_Log.Field
                   ("action", "process-instance-policy-probe")
                 & Dasyure_Log.Field ("remote-host", Remote_Host)
                 & Dasyure_Log.Field
                   ("outcome",
                    Dasyure_Spool_Helpers.Job_Result'Image (Outcome))
                 & Dasyure_Log.Field
                   ("retry",
                    (if Outcome = Dasyure_Spool_Helpers.Transient_Error
                     then "true" else "false")),
               Required_Fields =>
                 "action,remote-host,outcome,retry");
            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "output" then
         declare
            Inbox  : constant String := String_Field (Item, "inbox");
            Target_Actor : constant String :=
              String_Field (Item, "target_actor");
            Key_ID : constant String := String_Field (Item, "keyid");
            No_Retry : constant Boolean := Boolean_Field (Item, "no_retry");
            Status : Integer := 0;
            Delivery_Result :
              Dasyure_Queue_Worker_Helpers.Output_Delivery_Result;
            Delivery : Dasyure_S2S_HTTP.HTTP_Result;
            Deliver_Spent : Duration := 0.0;
            Out_User : Dasyure_Storage.User;
            Effective_Retry_Max : constant Natural :=
              Dasyure_Queue_Worker_Helpers.Effective_Output_Retry_Max
                (Config.Queue_Retry_Max);
            Timeout  : constant Duration :=
              Duration
                (if P_Status = 599 and then Config.Queue_Timeout_2 /= 0
                 then Config.Queue_Timeout_2
                 elsif P_Status /= 599 and then Config.Queue_Timeout /= 0
                 then Config.Queue_Timeout
                 else 6);
         begin
            if Inbox = ""
              or else Key_ID = ""
              or else Principal_UID = ""
              or else Dasyure_JSON.Kind (Message) = Dasyure_JSON.Null_Value
            then
               Dasyure_Log.Debug_XULF
                 (Context => "queue.output",
                  Event   => "discard",
                  Reason  => "missing-queue-fields",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 7241,
                  Site    => "xulf-04bdadbd-a390-4e0b-876b-ffe800b7512e",
                  Extra   =>
                    Dasyure_Log.Field ("action", "discard-output")
                    & Dasyure_Log.Field ("uid",
                      (if Has_User then To_String (User.UID) else "unknown"))
                    & Dasyure_Log.Field ("actor", Key_ID)
                    & Dasyure_Log.Field ("activity-type",
                      String_Field (Message, "type", "unknown"))
                    & Dasyure_Log.Field ("activity-id",
                      String_Field (Message, "id", "unknown"))
                    & Dasyure_Log.Field ("inbox",
                      (if Inbox = "" then "missing" else Inbox))
                    & Dasyure_Log.Field ("keyid-present",
                      (if Key_ID = "" then "false" else "true"))
                    & Dasyure_Log.Field ("principal-present",
                      (if Principal_UID = "" then "false" else "true"))
                    & Dasyure_Log.Field ("message-present",
                      (if Dasyure_JSON.Kind (Message)
                        = Dasyure_JSON.Null_Value then "false" else "true"))
                    & Dasyure_Log.Field ("status", 0)
                    & Dasyure_Log.Field ("previous-status", P_Status)
                    & Dasyure_Log.Field ("retry-count", Retries)
                    & Dasyure_Log.Field
                      ("max-retry-count", Effective_Retry_Max)
                    & Dasyure_Log.Field ("next-retry-count", Retries)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,actor,activity-type,activity-id,inbox,"
                    & "keyid-present,principal-present,message-present,status,"
                    & "previous-status,retry-count,max-retry-count,"
                    & "next-retry-count,retry");
               Count := Count + 1;
               return;
            end if;


            --  An instance that has not answered for days is not asked
            --  again: the job is closed, not deferred, and a line a day
            --  says so.
            if Dasyure_Dead_Instances.Is_Dead (Inbox) then
               if Dasyure_Dead_Instances.Should_Log_Drop (Inbox) then
                  Dasyure_Log.Warn_XULF
                    (Context => "queue.output",
                     Event   => "dropped",
                     Reason  => "dead-instance",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-3f6b0d82-9c14-4e7a-a2d5-8b1e7c4f0a96",
                     Extra   =>
                       Dasyure_Log.Field ("inbox", Inbox)
                       & Dasyure_Log.Field
                         ("host", Dasyure_Dead_Instances.Host_Of (Inbox))
                       & Dasyure_Log.Field
                         ("activity-type", String_Field (Message, "type"))
                       & Dasyure_Log.Field ("once-per", "day")
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "inbox,host,activity-type,once-per,retry");
               end if;
               Count := Count + 1;
               return;
            end if;

            if not Dasyure_Storage.Open_User
              (Config, Principal_UID, Out_User)
              or else To_String (Out_User.Actor) /= Key_ID
            then
               Outcome := Dasyure_Spool_Helpers.Permanent_Error;
               Count := Count + 1;
               return;
            end if;

            --  Audience (doc/audience.md): one control for one door of one
            --  post.  The door's servers are chosen now, on this thread,
            --  and each is sent the post once, in turn; whatever they
            --  answer, the control is done.
            if Boolean_Field (Item, "audience") then
               Send_Audience :
               declare
                  Door : constant Integer :=
                    Dasyure_JSON.Integer_Field (Item, "door", -1);
                  Activity_Type : constant String :=
                    String_Field (Message, "type");
                  Reached : constant Dasyure_JSON.Value :=
                    (if Dasyure_JSON.Has_Field (Item, "reached")
                     then Dasyure_JSON.Field (Item, "reached")
                     else Dasyure_JSON.Create_Array);
                  Payload : constant String := Dasyure_JSON.Write (Message);
                  Accepted, Refused : Natural := 0;
                  Chosen : Dasyure_JSON.Value;
                  Gauge : Dasyure_Spool_Gauges.Gauge;
                  Stopped : Boolean := False;

                  --  A Create whose post is no longer stored, or is a
                  --  Tombstone.  A Delete is never withdrawn.
                  function Withdrawn return Boolean is
                     Stored : Dasyure_JSON.Value;
                     ID : constant String :=
                       Object_ID (Object_Field (Message, "object"));
                  begin
                     return Activity_Type = "Create"
                       and then
                         (ID = ""
                          or else not Dasyure_Storage.Get_Object
                            (Config, ID, Stored)
                          or else Object_Type (Stored) = "Tombstone");
                  end Withdrawn;
               begin
                  if Door not in 0 .. 3 then
                     Outcome := Dasyure_Spool_Helpers.Invalid_Job;
                     Count := Count + 1;
                     return;
                  end if;
                  Gauge := Dasyure_Spool_Gauges.Of_State
                    (Dasyure_Spool_Helpers.V2_Audience_Of
                       (Dasyure_Spool_Helpers.V2_Lane (2 * Door)));
                  --  A post deleted while its control waited, or while
                  --  its door was sending, is not sent on: the author took
                  --  it back (legal compliance first).  Asked before the
                  --  first server and again before each next one.
                  if Withdrawn then
                     Dasyure_Log.Debug_XULF
                       (Context => "queue.audience", Event => "withdrawn",
                        Reason => "post-deleted",
                        File => "src/activitypub/dasyure_queue_worker.adb",
                        Line => 1,
                        Site => "xulf-5d2e9c71-3a86-4f0b-b147-9e60c2a8d3f5",
                        Extra => Dasyure_Log.Field ("activity-id",
                                   String_Field (Message, "id"))
                          & Dasyure_Log.Field ("door", Door)
                          & Dasyure_Log.Field ("retry", "false"),
                        Required_Fields => "activity-id,door,retry");
                     Outcome := Dasyure_Spool_Helpers.Permanent_Error;
                     Count := Count + 1;
                     return;
                  end if;

                  Chosen := Dasyure_Audience.Recipients
                    (Config, Reached, Door);
                  --  Best effort holds nothing against a server: what
                  --  these requests meet is not the dead-instance
                  --  register's, and its lock is not taken.
                  Dasyure_Dead_Instances.Set_Unrecorded (True);
                  for I in 1 .. Dasyure_JSON.Length (Chosen) loop
                     --  The thread moves at each server, not once a
                     --  control: slow servers are not a stuck thread.
                     Dasyure_Spool_Gauges.Advance (Gauge);
                     if I > 1 and then Withdrawn then
                        Stopped := True;
                        exit;
                     end if;
                     declare
                        Target : constant String := Dasyure_JSON.Get
                          (Dasyure_JSON.Element (Chosen, I));
                        Answer : Dasyure_S2S_HTTP.HTTP_Result;
                     begin
                        Answer := Dasyure_S2S_HTTP.Deliver_Audience
                          (Config, Out_User, Target, Payload, Timeout);
                        Dasyure_Audience.Note_Answer
                          (Config, Target, Answer.Status in 200 .. 299);
                        if Answer.Status in 200 .. 299 then
                           Accepted := Accepted + 1;
                        else
                           Refused := Refused + 1;
                        end if;
                     exception
                        when others =>
                           Dasyure_Audience.Note_Answer
                             (Config, Target, False);
                           Refused := Refused + 1;
                     end;
                  end loop;
                  Dasyure_Dead_Instances.Set_Unrecorded (False);
                  if Stopped then
                     --  Deleted in the middle of the turn: the rest of the
                     --  door's servers do not get it, and the control ends
                     --  in terminal like one withdrawn before it began.
                     Outcome := Dasyure_Spool_Helpers.Permanent_Error;
                  end if;
                  Dasyure_Log.Info_XULF
                    (Context => "queue.audience",
                     Event => (if Stopped then "withdrawn" else "sent"),
                     Reason => "best-effort",
                     File => "src/activitypub/dasyure_queue_worker.adb",
                     Line => 1,
                     Site => "xulf-a83f1c06-7e2d-4b59-9c14-2f6d0b8e7a31",
                     Extra => Dasyure_Log.Field ("uid", To_String (Out_User.UID))
                       & Dasyure_Log.Field ("activity-type", Activity_Type)
                       & Dasyure_Log.Field ("activity-id",
                           String_Field (Message, "id"))
                       & Dasyure_Log.Field ("door", Door)
                       & Dasyure_Log.Field ("servers",
                           Dasyure_JSON.Length (Chosen))
                       & Dasyure_Log.Field ("accepted", Accepted)
                       & Dasyure_Log.Field ("refused", Refused)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "uid,activity-type,activity-id,door,servers,accepted,"
                       & "refused,retry");
                  Count := Count + 1;
                  return;
               exception
                  when others =>
                     Dasyure_Dead_Instances.Set_Unrecorded (False);
                     raise;
               end Send_Audience;
            end if;

            declare
               use type Ada.Real_Time.Time;
               Delivery_Message : constant Dasyure_JSON.Value := Message;
               Started : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
            begin
               Dasyure_Outbound_Timing.Reset;
               Delivery := Dasyure_S2S_HTTP.Deliver
                 (Config,
                  Out_User,
                  Inbox,
                  Dasyure_JSON.Write (Delivery_Message),
                  Timeout,
                  Sync => Dasyure_Followers_Sync.Header_For
                    (Config, Out_User, Delivery_Message, Inbox));
               Deliver_Spent :=
                 Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Started);
            end;
            Status := Delivery.Status;
            Delivery_Result :=
              Dasyure_Queue_Worker_Helpers.Classify_Output_Delivery
                (Status, No_Retry);
            Dasyure_JSON.Set_Field (Item, "p_status", Integer'(if Status = 499 then 0 else Status));

            case Delivery_Result is
               when Dasyure_Queue_Worker_Helpers.Output_Delivered =>
                  null;
               when Dasyure_Queue_Worker_Helpers.Output_Retryable_Failure =>
                  Outcome := Dasyure_Spool_Helpers.Transient_Error;
               when Dasyure_Queue_Worker_Helpers.Output_Permanent_Failure =>
                  Outcome := Dasyure_Spool_Helpers.Permanent_Error;
            end case;

            --  One line per remote delivery at the operator's log level:
            --  INFO when the inbox accepted the activity, ERR otherwise.
            declare
               Delivery_Reason : constant String :=
                 (case Delivery_Result is
                    when Dasyure_Queue_Worker_Helpers.Output_Delivered =>
                      "http-success",
                    when
                      Dasyure_Queue_Worker_Helpers.Output_Retryable_Failure =>
                      "retryable-http-status",
                    when
                      Dasyure_Queue_Worker_Helpers.Output_Permanent_Failure =>
                      (if Status = 421
                       then "misdirected-inbox-terminal"
                       else "permanent-http-status"));
               Delivery_Extra : constant String :=
                 Dasyure_Log.Field ("action", "signed-post")
                 & Dasyure_Log.Field ("uid", To_String (Out_User.UID))
                 & Dasyure_Log.Field ("actor", String_Field (Message, "actor"))
                 & Dasyure_Log.Field ("keyid", Key_ID)
                 & Dasyure_Log.Field ("activity-type",
                   String_Field (Message, "type"))
                 & Dasyure_Log.Field ("activity-id",
                   String_Field (Message, "id"))
                 & Dasyure_Log.Field
                   ("object-id", Object_ID (Object_Field (Message, "object")))
                 & Dasyure_Log.Field
                   ("object-type", Object_Type (Object_Field (Message, "object")))
                 & Dasyure_Log.Field ("inbox", Inbox)
                 & Dasyure_Log.Field ("status", Status)
                 & Dasyure_Log.Field ("previous-status", P_Status)
                 & Dasyure_Log.Field ("retry-count", Retries)
                 & Dasyure_Log.Field
                   ("max-retry-count", Effective_Retry_Max)
                 & Dasyure_Log.Field ("timeout-seconds", Integer (Timeout))
                 --  The other limit: a server that took the request and
                 --  says nothing is given up on sooner than the deadline.
                 & Dasyure_Log.Field
                   ("first-byte-timeout-seconds",
                    Integer (Native_HTTP_Client.First_Byte_Timeout_MS / 1000))
                 --  Where the time went: resolving names, the HTTP
                 --  exchanges (more than one when the peer's signature
                 --  support was looked up or a signature was retried),
                 --  and the whole of it.
                 & Dasyure_Log.Field
                   ("resolve-ms", Dasyure_Outbound_Timing.Resolve_MS)
                 & Dasyure_Log.Field
                   ("http-ms", Dasyure_Outbound_Timing.HTTP_MS)
                 & Dasyure_Log.Field
                   ("http-requests", Dasyure_Outbound_Timing.HTTP_Requests)
                 & Dasyure_Log.Field
                   ("deliver-ms",
                    (if Deliver_Spent >= Duration (Natural'Last / 1_000)
                     then Natural'Last
                     else Natural (Deliver_Spent * 1_000)))
                 & Dasyure_Log.Field
                   ("content-type", To_String (Delivery.Content_Type))
                 & Dasyure_Log.Field
                   ("response-bytes", To_String (Delivery.Payload)'Length)
                 --  What a refusing inbox says is the only account of why:
                 --  Lemmy answers a 400 with {"error":"..."} and nothing
                 --  else.  The start of it, on failures only.
                 & Dasyure_Log.Field
                   ("response-excerpt",
                    (if Delivery_Result in
                          Dasyure_Queue_Worker_Helpers.Output_Delivered
                     then ""
                     else Response_Excerpt (To_String (Delivery.Payload))))
                 & Dasyure_Log.Field
                   ("retry",
                    (case Delivery_Result is
                       when
                         Dasyure_Queue_Worker_Helpers
                           .Output_Retryable_Failure => "true",
                       when others => "false"));
               Delivery_Required : constant String :=
                 "action,uid,actor,keyid,activity-type,activity-id,object-id,"
                 & "object-type,inbox,status,previous-status,retry-count,"
                 & "max-retry-count,timeout-seconds,resolve-ms,http-ms,"
                 & "http-requests,deliver-ms,content-type,"
                 & "response-bytes,retry";
            begin
               if Delivery_Result in
                 Dasyure_Queue_Worker_Helpers.Output_Delivered
               then
                  Dasyure_Log.Info_XULF
                    (Context => "queue.output",
                     Event   => "delivered",
                     Reason  => Delivery_Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 7419,
                     Site    => "xulf-7ed075fa-5efb-4f48-b925-86b7316b113b",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               elsif Delivery_Result in
                 Dasyure_Queue_Worker_Helpers.Output_Retryable_Failure
               then
                  Dasyure_Log.Warn_XULF
                    (Context => "queue.output",
                     Event   => "delivery-failed",
                     Reason  => Delivery_Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 7419,
                     Site    => "xulf-1e6c3a92-8b4d-4f57-9a0c-2d7e5b8f4c61",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               elsif Dasyure_Account_Block_Helpers
                       .Is_Account_Block_Rejection (Status)
               then
                  --  410 is the peer's statement that the account is gone:
                  --  it feeds the automatic block, it is not our error.
                  Dasyure_Log.Warn_XULF
                    (Context => "queue.output",
                     Event   => "delivery-failed",
                     Reason  => "remote-account-gone",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-4d7b2e93-6a1c-4f58-9e0b-3c8d5a7f1e26",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               elsif Status = 403 then
                  --  The peer refuses us: its choice, not our error; one
                  --  try, no retry.
                  Dasyure_Log.Warn_XULF
                    (Context => "queue.output",
                     Event   => "delivery-failed",
                     Reason  => "remote-refused",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-8b3e5d17-2c9a-4f60-b4d1-7e6a0c9f3b52",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               else
                  Dasyure_Log.Error_XULF
                    (Context => "queue.output",
                     Event   => "delivery-failed",
                     Reason  => Delivery_Reason,
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 7419,
                     Site    => "xulf-1e6c3a92-8b4d-4f57-9a0c-2d7e5b8f4c61",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               end if;
            end;
            if Delivery_Result not in
                 Dasyure_Queue_Worker_Helpers.Output_Delivered
            then
               Dasyure_Stats.Count_Host
                 (Dasyure_Stats.Outbound_Failed,
                  Dasyure_URL_Helpers.Normalize_Host
                    (Dasyure_URL_Helpers.Hostname_From_URL (Inbox)));
            end if;

            declare
               Remote_Host : constant String :=
                 Dasyure_URL_Helpers.Normalize_Host
                   (Dasyure_URL_Helpers.Hostname_From_URL (Inbox));
               --  A machine that is not there has blocked nobody: a
               --  network failure is the dead-instance register's, and
               --  never moves the counter that leads to an opacity probe.
               Policy_Record : constant Integer :=
                 (if Status not in 200 .. 299
                    and then Dasyure_Remote_Failure.Noted
                  then 0
                  else Dasyure_Storage.Instance_Policy_Delivery_Record
                    (Config,
                     Inbox,
                     Successful => Status in 200 .. 299));
               Enqueued : constant Boolean :=
                 Policy_Record = 1
                 and then Dasyure_Instance_Policy_Helpers.Valid_Probe_Host
                   (Remote_Host)
                 and then Dasyure_Queue_Publisher
                   .Publish_Instance_Policy_Probe
                     (To_String (Config.Basedir), Remote_Host);
            begin
               if Policy_Record /= 0 then
                  Dasyure_Log.Debug_XULF
                    (Context => "queue.instance-policy",
                     Event   => "probe-trigger-result",
                     Reason  =>
                       (if Policy_Record < 0 then "counter-storage-failed"
                        elsif Enqueued then "failure-threshold-reached"
                        else "probe-enqueue-failed"),
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-8ab91db3-87f4-4ca4-ad4e-83f392c963c4",
                     Extra   =>
                       Dasyure_Log.Field
                         ("action", "enqueue-instance-policy-probe")
                       & Dasyure_Log.Field ("inbox", Inbox)
                       & Dasyure_Log.Field ("remote-host", Remote_Host)
                       & Dasyure_Log.Field ("status", Status)
                       & Dasyure_Log.Field
                         ("counter-result", Policy_Record)
                       & Dasyure_Log.Field
                         ("enqueued", Boolean'Image (Enqueued))
                       & Dasyure_Log.Field
                         ("retry", (if Enqueued then "false" else "true")),
                     Required_Fields =>
                       "action,inbox,remote-host,status,counter-result,"
                       & "enqueued,retry");
               end if;
            end;

            if Target_Actor /= ""
              and then
                ((Status >= 200 and then Status <= 299)
                 or else
                   (Retries = 0
                    and then
                      Dasyure_Account_Block_Helpers
                        .Is_Account_Block_Rejection (Status)))
            then
               declare
                  Account_Event : constant
                    Dasyure_Account_Block_Helpers.Account_Block_Event :=
                      (if Status >= 200 and then Status <= 299
                       then Dasyure_Account_Block_Helpers.Delivery_Accepted
                       else
                         Dasyure_Account_Block_Helpers
                           .Delivery_Block_Rejected);
                  Account_Result : constant Integer :=
                    Dasyure_Storage.Account_Block_Record
                      (Config, Out_User, Target_Actor, Account_Event);
               begin
                  Dasyure_Log.Debug_XULF
                    (Context => "queue.output",
                     Event   => "account-block-signal",
                     Reason  =>
                       (if Status >= 200 and then Status <= 299
                        then "target-account-accepted-delivery"
                        else "target-account-returned-block-status"),
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 7535,
                     Site    => "xulf-b1fead11-0a69-4e58-9727-c9b3b2b94acd",
                     Extra   =>
                       Dasyure_Log.Field ("action", "record-account-signal")
                       & Dasyure_Log.Field
                         ("uid", To_String (Out_User.UID))
                       & Dasyure_Log.Field
                         ("actor", String_Field (Message, "actor"))
                       & Dasyure_Log.Field ("target-actor", Target_Actor)
                       & Dasyure_Log.Field ("inbox", Inbox)
                       & Dasyure_Log.Field ("status", Status)
                       & Dasyure_Log.Field ("previous-status", P_Status)
                       & Dasyure_Log.Field ("retry-count", Retries)
                       & Dasyure_Log.Field ("result", Account_Result)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,uid,actor,target-actor,inbox,status,"
                       & "previous-status,retry-count,result,retry");
               end;
            end if;

            Count := Count + 1;
            return;
         end;
      elsif Type_Name /= "input" then
         Outcome := Dasyure_Spool_Helpers.Invalid_Job;
         Dasyure_Log.Debug_XULF
           (Context => "queue.item",
            Event   => "skipped",
            Reason  => "unexpected-envelope-type",
            File    => "src/activitypub/dasyure_queue_worker.adb",
            Line    => 7611,
            Site    => "xulf-b02ea78b-1709-4241-91b3-f8f78bad60fe",
            Extra   =>
              Dasyure_Log.Field ("envelope-type", Type_Name)
              & Dasyure_Log.Field ("retries", Integer (Retries))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "envelope-type,retries,retry");
         Count := Count + 1;
         return;
      end if;

      Dasyure_Log.Debug_XULF
        (Context => "queue.input",
         Event   => "processing",
         Reason  => "queue-message-dispatch",
         File    => "src/activitypub/dasyure_queue_worker.adb",
         Line    => 7626,
         Site    => "xulf-9ac19097-fc6c-4050-81d0-16aaa501ee10",
         Extra   =>
           Dasyure_Log.Field
             ("scope",
              (if Has_User then "user:" & To_String (User.UID) else "shared"))
           & Dasyure_Log.Field
             ("uid", (if Has_User then To_String (User.UID) else "n/a"))
           & Dasyure_Log.Field
             ("type", String_Field (Message, "type", "(missing)"))
           & Dasyure_Log.Field
             ("actor", String_Field (Message, "actor", "(missing)"))
           & Dasyure_Log.Field
             ("activity-id", String_Field (Message, "id", "(missing)"))
           & Dasyure_Log.Field ("retries", Integer (Retries)),
         Required_Fields => "scope,uid,type,actor,activity-id,retries");

      Result := Process_Input_Message
        (Config, Has_User, User, Request, Message, Verified_Key_ID,
         Parent_Job_ID, Parent_Order_Key);

      Dasyure_Log.Debug_XULF
        (Context => "queue.input",
         Event   => "result",
         Reason  => "queue-message-processed",
         File    => "src/activitypub/dasyure_queue_worker.adb",
         Line    => 7650,
         Site    => "xulf-b13ebff7-3a98-4923-925a-6bb81eab8875",
         Extra   =>
           Dasyure_Log.Field ("result", Result_Label (Result))
           & Dasyure_Log.Field ("action", Result_Action (Result))
           & Dasyure_Log.Field ("retry", Result_Retry (Result))
           & Dasyure_Log.Field
             ("scope",
              (if Has_User then "user:" & To_String (User.UID) else "shared"))
           & Dasyure_Log.Field
             ("uid", (if Has_User then To_String (User.UID) else "n/a"))
           & Dasyure_Log.Field
             ("type", String_Field (Message, "type", "(missing)"))
           & Dasyure_Log.Field
             ("actor", String_Field (Message, "actor", "(missing)"))
           & Dasyure_Log.Field
             ("activity-id", String_Field (Message, "id", "(missing)"))
           & Dasyure_Log.Field ("retries", Integer (Retries)),
         Required_Fields =>
           "result,action,retry,scope,uid,type,actor,activity-id,retries");

      if Result = Transient_Error then
         Outcome := Dasyure_Spool_Helpers.Transient_Error;
      elsif Result = Fatal_Error then
         Outcome := Dasyure_Spool_Helpers.Permanent_Error;
      elsif Result = Propagate_To_Users then
         declare
            Activity : constant
              Dasyure_Inbound_Disposition_Helpers.Activity_Class :=
                Dasyure_Inbound_Disposition_Helpers.Classify_Activity
                  (String_Field (Message, "type"));
            Object : constant Dasyure_JSON.Value := Object_Field (Message, "object");
            Actor : constant String := String_Field (Message, "actor");
            Request_Host : constant String :=
              Dasyure_URL_Helpers.Normalize_Host
                (String_Field (Request, "host"));
            Canonical_Host : constant String :=
              Dasyure_URL_Helpers.Normalize_Host
                (To_String (Config.Host));
            Alias_Request : constant Boolean :=
              Request_Host /= ""
              and then Request_Host /= Canonical_Host
              and then Dasyure_Webfinger_Aliases.Host_Is_Configured_Alias
                (Config, Request_Host);
            Audience : constant
              Dasyure_Inbound_Disposition_Helpers.Audience_Class :=
                Inbound_Audience (Message, Object, Actor);
            --  The validation stage already checked the sender and recorded
            --  its verdict (and its side effects: readmission proof, probe)
            --  in data.validation. Jobs that skipped it (trusted publish
            --  path, jobs spooled before the stage existed) are checked here.
            Verdict : constant Dasyure_JSON.Value :=
              Optional_Object_Field (Item, "validation");
            Validated : constant Boolean :=
              Dasyure_JSON.Kind (Verdict) = Dasyure_JSON.Object_Value;
            --  Opacity does not reject anything arriving any more: it
            --  delays it at reception instead, and by the time a job is
            --  worked its due date has passed.  An older verdict on
            --  disk may still say it rejected, and is honoured as the
            --  record of a decision already taken.
            Opaque_Rejected : constant Boolean :=
              (if Validated then Boolean_Field (Verdict, "opaque_rejected")
               else False);
            Manually_Nuked : constant Boolean :=
              (if Validated then Boolean_Field (Verdict, "manual_nuke")
               else Dasyure_Storage.Is_Instance_Manually_Blocked
                 (Config, Actor));
            Auto_Nuked : constant Boolean :=
              (if Validated then Boolean_Field (Verdict, "automatic_nuke")
               else Dasyure_Storage.Is_Instance_Automatically_Blocked
                 (Config, Actor));
            --  Nothing here readmits any more.  The shared inbox was
            --  the reason this existed -- an instance reaching us only
            --  that way had no other road back -- but a blocked
            --  instance is refused at the door now, on every path, and
            --  what arrives from one that merely silenced us never
            --  proved anything about our standing with it.  The daily
            --  sweep asks the probes and lifts the block when they
            --  answer clear.
            Plan : constant
              Dasyure_Inbound_Disposition_Helpers.Disposition_Plan :=
                Dasyure_Inbound_Disposition_Helpers.Decide
                  ((Stage => Dasyure_Inbound_Disposition_Helpers
                               .Global_S2S_Routing,
                    Authority =>
                      (if Alias_Request
                       then Dasyure_Inbound_Disposition_Helpers.Alias_Authority
                       else Dasyure_Inbound_Disposition_Helpers
                         .Canonical_Authority),
                    Activity => Activity,
                    Structurally_Valid =>
                      Dasyure_JSON.Kind (Message) = Dasyure_JSON.Object_Value and then Actor /= "",
                    Already_Processed => False,
                    Audience => Audience,
                    Targets_Local_Alias =>
                      Dasyure_Webfinger_Aliases
                        .Activity_Targets_Configured_Alias (Config, Message),
                    Relevant_To_Local_User => False,
                    Explicit_Local_Citation => False,
                    Manually_Nuked_Instance => Manually_Nuked,
                    Automatically_Nuked => Auto_Nuked,
                    Serious_Activity => Verified_Key_ID /= "",
                    Opaque_Signal_Allowed => not Opaque_Rejected,
                    Has_Parent => In_Reply_To (Object) /= ""));
            User_Root : constant String :=
              Ada.Directories.Compose
                (To_String (Config.Basedir), "user");
            Search : Dasyure_FS.Search_Type;
            Ent    : Ada.Directories.Directory_Entry_Type;
            Search_Open : Boolean := False;
            Propagated_Count : Natural := 0;
            Federated_Result : Federated_Store_Result := Federated_Rejected;
            --  What the federated timeline would take: a public post, or
            --  the Delete of content it may hold.
            Federable : constant Boolean :=
              Plan.Federated
              or else
                (Activity = Dasyure_Inbound_Disposition_Helpers.Delete_Content
                 and then Plan.Protocol_State);
            Archived_No_Destination : Boolean := False;
         begin
            if Auto_Nuked then
               Dasyure_Log.Info_XULF
                 (Context => "queue.disposition",
                  Event   => "rejected",
                  Reason  => "automatic-instance-nuke",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-5c8e2a17-4d9b-4f36-a1e0-7b3f6d2c9a58",
                  Extra   =>
                    Dasyure_Log.Field ("actor", Actor)
                    & Dasyure_Log.Field
                      ("activity-type", String_Field (Message, "type"))
                    & Dasyure_Log.Field
                      ("activity-id", String_Field (Message, "id"))
                    & Dasyure_Log.Field
                      ("signed", (if Verified_Key_ID /= "" then "true" else "false"))
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "actor,activity-type,activity-id,signed,retry");
            end if;
            Dasyure_Log.Debug_XULF
              (Context => "queue.disposition",
               Event   => "selected",
               Reason  =>
                 Dasyure_Inbound_Disposition_Helpers.Decision_Reason'Image
                   (Plan.Reason),
               File    => "src/activitypub/dasyure_queue_worker.adb",
               Line    => 1,
               Site    => "xulf-cf097fd6-acde-48c0-a03f-5345c391c3b5",
               Extra   =>
                 Dasyure_Log.Field ("action", "route-global-input")
                 & Dasyure_Log.Field ("activity-id", String_Field (Message, "id"))
                 & Dasyure_Log.Field ("activity-type", String_Field (Message, "type"))
                 & Dasyure_Log.Field ("actor", Actor)
                 & Dasyure_Log.Field ("request-host", Request_Host)
                 & Dasyure_Log.Field ("alias-authority", Boolean'Image (Alias_Request))
                 & Dasyure_Log.Field
                   ("audience",
                    Dasyure_Inbound_Disposition_Helpers.Audience_Class'Image
                      (Audience))
                 & Dasyure_Log.Field ("fan-out", Boolean'Image (Plan.Fan_Out))
                 & Dasyure_Log.Field ("federated", Boolean'Image (Plan.Federated))
                 & Dasyure_Log.Field
                   ("outcome",
                    Dasyure_Inbound_Disposition_Helpers.Terminal_Outcome'Image
                      (Plan.Outcome))
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,activity-id,activity-type,actor,request-host,"
                 & "alias-authority,audience,fan-out,federated,outcome,retry");

            --  A message reaches either the timelines of the users it is
            --  for or the federated timeline, never both
            --  (doc/federated-user.md).  The federated user's own copy only
            --  stores and publishes; the shared-inbox job only routes.
            if Principal_UID = Dasyure_Storage.Federated_UID then
               if Federable then
                  Federated_Result := Store_Public_Federated
                    (Publish_Delete_View => Plan.Federated);
                  if Federated_Result = Federated_Retry then
                     Outcome := Dasyure_Spool_Helpers.Transient_Error;
                  end if;
               end if;
               Count := Count + 1;
               return;
            end if;

            if Plan.Fan_Out and then Dasyure_FS.Exists (User_Root) then
               Dasyure_FS.Start_Search
                 (Search, User_Root, "", [Ada.Directories.Directory => True,
                                          others => False]);
               Search_Open := True;
               while Dasyure_FS.More_Entries (Search) loop
                  Dasyure_FS.Get_Next_Entry (Search, Ent);
                  declare
                     UID : constant String :=
                       Ada.Directories.Simple_Name (Ent);
                     Local_User : Dasyure_Storage.User;
                  begin
                     if UID /= "." and then UID /= ".."
                       and then Dasyure_Storage.Open_User
                         (Config, UID, Local_User)
                       and then Is_Message_For_User (Config, Local_User, Message)
                     then
                        Propagated_Count := Propagated_Count + 1;
                        if not Dasyure_Queue_Publisher.Publish_Input_Child
                          (To_String (Config.Basedir),
                           UID,
                           Parent_Job_ID,
                           Message,
                           Request,
                           Verified_Key_ID)
                        then
                           Outcome := Dasyure_Spool_Helpers.Transient_Error;
                           Dasyure_Log.Error_XULF
                             (Context => "queue.input",
                              Event   => "propagate-failed",
                              Reason  => "shared-user-enqueue-failed",
                              File    =>
                                "src/activitypub/dasyure_queue_worker.adb",
                              Line    => 8345,
                              Extra   =>
                                Dasyure_Log.Field
                                  ("action", "propagate-shared-input")
                                & Dasyure_Log.Field ("uid", UID)
                                & Dasyure_Log.Field
                                  ("type",
                                   String_Field
                                     (Message, "type", "(missing)"))
                                & Dasyure_Log.Field
                                  ("actor",
                                   String_Field
                                     (Message, "actor", "(missing)"))
                                & Dasyure_Log.Field
                                  ("activity-id",
                                   String_Field (Message, "id", "(missing)"))
                                & Dasyure_Log.Field ("retry", "true"));
                        end if;
                     end if;
                  end;
               end loop;
               Dasyure_FS.End_Search (Search);
               Search_Open := False;
            end if;


            --  For nobody here: the federated user takes it.  A Delete
            --  goes there as well, to reach what it published.
            if Outcome /= Dasyure_Spool_Helpers.Transient_Error
              and then Federable
              and then
                (Propagated_Count = 0
                 or else Activity =
                   Dasyure_Inbound_Disposition_Helpers.Delete_Content)
            then
               if Dasyure_Queue_Publisher.Publish_Input_Child
                 (To_String (Config.Basedir),
                  Dasyure_Storage.Federated_UID,
                  Parent_Job_ID,
                  Message,
                  Request,
                  Verified_Key_ID)
               then
                  Federated_Result := Federated_Applied;
               else
                  Outcome := Dasyure_Spool_Helpers.Transient_Error;
                  Dasyure_Log.Error_XULF
                    (Context => "queue.input",
                     Event   => "propagate-failed",
                     Reason  => "federated-enqueue-failed",
                     File    => "src/activitypub/dasyure_queue_worker.adb",
                     Line    => 8346,
                     Site    => "xulf-302a7667-e8ca-41e9-a0c2-41d2d5bf3147",
                     Extra   =>
                       Dasyure_Log.Field ("action", "route-to-federated")
                       & Dasyure_Log.Field
                           ("activity-id", String_Field (Message, "id", "(missing)"))
                       & Dasyure_Log.Field ("retry", "true"),
                     Required_Fields => "action,activity-id,retry");
               end if;
            end if;

            if Outcome /= Dasyure_Spool_Helpers.Transient_Error
              and then Propagated_Count = 0
              and then Federated_Result /= Federated_Applied
            then
               Archived_No_Destination :=
                 Dasyure_Storage.Archive_Ignored (Config, Message);
               if not Archived_No_Destination then
                  Outcome := Dasyure_Spool_Helpers.Transient_Error;
               end if;
            end if;

            --  Where it went: its users, the federated user, or nowhere
            --  (ignored/); with the accepted line, an id is followed to
            --  its end.
            Dasyure_Log.Info_XULF
              (Context => "queue.input",
               Event   => "routed",
               Reason  =>
                 (if Propagated_Count > 0 and then Federated_Result = Federated_Applied
                  then "users-and-federated"
                  elsif Propagated_Count > 0 then "users"
                  elsif Federated_Result = Federated_Applied then "federated"
                  elsif Archived_No_Destination then "ignored"
                  else "nowhere"),
               File    => "src/activitypub/dasyure_queue_worker.adb",
               Line    => 2,
               Site    => "xulf-37cf1690-35fe-4adc-b364-db1cfb6f8935",
               Extra   =>
                 Dasyure_Log.Field ("activity-id", String_Field (Message, "id", "(missing)"))
                 & Dasyure_Log.Field ("users", Propagated_Count)
                 & Dasyure_Log.Field
                     ("retry", (if Outcome = Dasyure_Spool_Helpers.Transient_Error
                                then "true" else "false")),
               Required_Fields => "activity-id,users,retry");
            Dasyure_Log.Debug_XULF
              (Context => "queue.disposition",
               Event   => "completed",
               Reason  =>
                 (if Outcome = Dasyure_Spool_Helpers.Transient_Error
                  then "effect-incomplete"
                  elsif Plan.Outcome = Dasyure_Inbound_Disposition_Helpers.Rejected
                  then "explicit-rejection"
                  elsif Plan.Outcome = Dasyure_Inbound_Disposition_Helpers.Duplicate
                  then "explicit-duplicate"
                  elsif Plan.Federated
                    and then Federated_Result = Federated_Rejected
                  then "federated-object-rejected"
                  elsif Archived_No_Destination
                  then "archived-no-destination"
                  else "effects-applied"),
               File    => "src/activitypub/dasyure_queue_worker.adb",
               Line    => 1,
               Site    => "xulf-d25dfb38-c885-4de9-a5fc-d4e1dc1e2014",
               Extra   =>
                 Dasyure_Log.Field ("action", "complete-global-routing")
                 & Dasyure_Log.Field ("activity-id", String_Field (Message, "id"))
                 & Dasyure_Log.Field ("activity-type", String_Field (Message, "type"))
                 & Dasyure_Log.Field ("actor", Actor)
                 & Dasyure_Log.Field ("propagated-count", Propagated_Count)
                 & Dasyure_Log.Field
                   ("federated-result", Federated_Store_Result'Image (Federated_Result))
                 & Dasyure_Log.Field
                   ("archived-no-destination",
                    Boolean'Image (Archived_No_Destination))
                 & Dasyure_Log.Field
                   ("retry",
                    Boolean'Image
                      (Outcome = Dasyure_Spool_Helpers.Transient_Error)),
               Required_Fields =>
                 "action,activity-id,activity-type,actor,propagated-count,"
                 & "federated-result,archived-no-destination,retry");
         exception
            when Error : others =>
               if Search_Open then
                  Dasyure_FS.End_Search (Search);
               end if;
               Dasyure_Log.Error_XULF
                 (Context => "queue.input",
                  Event   => "propagate-failed",
                  Reason  => "shared-user-scan-exception",
                  File    => "src/activitypub/dasyure_queue_worker.adb",
                  Line    => 8374,
                  Extra   =>
                    Dasyure_Log.Field
                      ("action", "propagate-shared-input")
                    & Dasyure_Log.Field ("user-root", User_Root)
                    & Dasyure_Log.Field
                      ("type", String_Field (Message, "type", "(missing)"))
                    & Dasyure_Log.Field
                      ("actor", String_Field (Message, "actor", "(missing)"))
                    & Dasyure_Log.Field
                      ("activity-id",
                       String_Field (Message, "id", "(missing)"))
                    & Dasyure_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Dasyure_Log.Field ("retry", "true"));
               raise;
         end;
      end if;

      Count := Count + 1;
   exception
      when Error : others =>
         Outcome := Dasyure_Spool_Helpers.Transient_Error;
         Dasyure_Log.Error_XULF
           (Context => "queue.worker",
            Event   => "effect-failed",
            Reason  => "job-effect-exception",
            File    => "src/activitypub/dasyure_queue_worker.adb",
            Line    => 9880,
            Extra   =>
              Dasyure_Log.Field ("action", "execute-job")
              & Dasyure_Log.Field ("job-id", Parent_Job_ID)
              & Dasyure_Log.Field ("type", Type_Name)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "true"));
   end Process_Queue_Item;
