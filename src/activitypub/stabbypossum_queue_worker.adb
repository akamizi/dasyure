with Stabbypossum_Legacy_Fields;
with Stabbypossum_Account_Lists;
use type Stabbypossum_Account_Lists.Import_Outcome;
with Stabbypossum_Dead_Instances;
with Stabbypossum_Groups.Federation;
with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_JSON;
with Stabbypossum_Spool_Retention;
separate (Stabbypossum_Queue)
   procedure Process_Queue_Item
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Item     : in out Stabbypossum_JSON.Value;
      Has_User : Boolean;
      User     : Stabbypossum_Storage.User;
      Principal_UID : String;
      Verified_Key_ID : String;
      Envelope_Source :
        Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      Parent_Job_ID : String;
      Parent_Order_Key : String;
      Count    : in out Natural;
      Outcome  : out Stabbypossum_Spool_Helpers.Job_Result)
   is
      use Stabbypossum_JSON;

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
        Stabbypossum_Local_Delivery_Emission_Helpers
          .Pending_Status_Update_Action;
      use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;

      --  Who wrote what this delivery carries.  A projection of a note
      --  names its author in attributedTo; an activity names it in
      --  actor.  Either way it is one account, which is what makes the
      --  question answerable here and not before the payload was
      --  expanded into one per reader.
      function Muted_Author
        (Reader : Stabbypossum_Storage.User;
         Job    : Stabbypossum_JSON.Value) return Boolean
      is
         Projection : constant Stabbypossum_JSON.Value :=
           Object_Field (Job, "projection");
         Author : constant String :=
           (if String_Field (Projection, "attributedTo") /= ""
            then String_Field (Projection, "attributedTo")
            else String_Field (Projection, "actor"));
      begin
         return Author /= ""
           and then Stabbypossum_Storage.Is_Muted (Reader, Author);
      exception
         when others =>
            return False;
      end Muted_Author;

      --  One local delivery, one reader, one projection.  If the
      --  projection says its text is Markdown, this is where it stops
      --  being Markdown.
      Type_Name : constant String := String_Field (Item, "type", "output");
      Message   : constant Stabbypossum_JSON.Value := Object_Field (Item, "message");
      Request   : constant Stabbypossum_JSON.Value := Object_Field (Item, "req");
      Retries   : constant Natural := Natural_Field (Item, "retries");
      P_Status  : constant Integer :=
        Integer (Natural_Field (Item, "p_status"));
      Result    : Input_Result;

      function Queued_Message_Is_Poll_Vote return Boolean is
         Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
         Parent : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
         Parent_ID : constant String := In_Reply_To (Object);
      begin
         return Stabbypossum_Instance_Policy_Helpers.Is_Poll_Vote_Shape
           (String_Field (Message, "type"), Object_Type (Object),
            String_Field (Object, "name") /= "",
            Parent_ID /= ""
            and then Stabbypossum_Storage.Get_Object (Config, Parent_ID, Parent)
            and then Object_Type (Parent) = "Question");
      end Queued_Message_Is_Poll_Vote;

      function Opaque_Output_Action (Inbox : String)
        return Stabbypossum_Instance_Policy_Helpers.Opaque_Activity_Action
      is
         Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
         Signal : constant
           Stabbypossum_Instance_Policy_Helpers.Opaque_Signal_Kind :=
             Stabbypossum_Instance_Policy_Helpers.Classify_Opaque_Signal
               (Activity_Type => String_Field (Message, "type"),
                Object_Type => Object_Type (Object),
                Is_Poll_Vote => Queued_Message_Is_Poll_Vote,
                Is_Validated_Group_Transport => False);
      begin
         return Stabbypossum_Instance_Policy_Helpers
           .Select_Opaque_Activity_Action
             (Instance_Is_Opaque =>
                Stabbypossum_Storage.Is_Instance_Opaque (Config, Inbox),
              Direction => Stabbypossum_Instance_Policy_Helpers.Outbound_S2S,
              Signal => Signal);
      end Opaque_Output_Action;

      type Federated_Store_Result is
        (Federated_Applied, Federated_Rejected, Federated_Retry);

      function Store_Public_Federated
        (Publish_Delete_View : Boolean := True) return Federated_Store_Result
      is
         Activity_Type : constant String :=
           String_Field (Message, "type");
         Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
         Actor : constant String := String_Field (Message, "actor");
         --  The community rule reads only stored objects, which are nobody's
         --  in particular.
         Nobody : Stabbypossum_Storage.User;

         function Store_Content
           (Candidate : Stabbypossum_JSON.Value;
            Announcer : String := "";
            Expected_Author : String := "";
            Replace_Canonical : Boolean := False) return Federated_Store_Result
         is
            Stored_Object : Stabbypossum_JSON.Value := Candidate;
            ID : constant String := String_Field (Candidate, "id");
            Kind : constant String := Object_Type (Candidate);
            Author : constant String := Attributed_To (Candidate);
            Existing : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            Evidence : Stabbypossum_Delete_Evidence.Evidence_State;
            Upsert_Action : Stabbypossum_Delete_Evidence_Helpers.Upsert_Action;

            function Publish_Federated return Boolean is
               Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
                 Stabbypossum_Local_Delivery.Federated_Target (Config);
               Entry_Key : Unbounded_String;
               Lookup : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
               Reservation :
                 Stabbypossum_Local_Delivery.Entry_Key_Reservation_Status;
               Records : Natural := 0;
               Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;
               Projection : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            begin
               Stabbypossum_Local_Delivery.Find_Entry_Key
                 (Target, ID, ID, Entry_Key, Lookup);
               if Lookup =
                 Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered
               then
                  Stabbypossum_Local_Delivery.Recover_Journal
                    (Target, Records, Recovery);
                  if Recovery not in
                    Stabbypossum_Local_Delivery.Journal_Recovery_Ready
                    | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
                  then
                     return False;
                  end if;
                  Stabbypossum_Local_Delivery.Find_Entry_Key
                    (Target, ID, ID, Entry_Key, Lookup);
               end if;
               if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Not_Found then
                  Stabbypossum_Local_Delivery.Reserve_Entry_Key
                    (Target        => Target,
                     Entry_ID      => ID,
                     Object_ID     => ID,
                     Suggested_Key => Parent_Order_Key,
                     Entry_Key     => Entry_Key,
                     Status        => Reservation);
                  if Reservation not in
                    Stabbypossum_Local_Delivery.Entry_Key_Reserved
                    | Stabbypossum_Local_Delivery.Entry_Key_Reservation_Reused
                  then
                     return False;
                  end if;
               elsif Lookup /= Stabbypossum_Local_Delivery.Entry_Key_Found then
                  return False;
               end if;
               Projection := Stabbypossum_Status_Projection.Timeline.For_Timeline
                 (Config, Nobody, Stored_Object, Announcer);
               if Stabbypossum_JSON.Kind (Projection) /= Stabbypossum_JSON.Object_Value then
                  return False;
               end if;
               return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
                 (Base            => To_String (Config.Basedir),
                  UID             => "",
                  Parent_Job_ID   => Parent_Job_ID,
                  Timeline        => Stabbypossum_Local_Delivery.Federated_Timeline,
                  Operation       => Stabbypossum_Local_Delivery.Upsert_Operation,
                  Entry_Key       => To_String (Entry_Key),
                  Mutation_Key    => Parent_Order_Key,
                  Entry_ID        => ID,
                  Object_ID       => ID,
                  Revision        =>
                    Stabbypossum_Status_Projection.Revision (Projection),
                  Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
                  Projection      => Projection);
            end Publish_Federated;
         begin
            if Stabbypossum_JSON.Kind (Candidate) /= Stabbypossum_JSON.Object_Value
              or else ID = ""
              or else not Stabbypossum_ActivityPub_Helpers
                .Is_Safe_Actor_Or_ID_URI (ID)
              or else not Matches
                (Kind, "Note|Article|Question|Audio|Video|Event")
              or else not Is_Public (Candidate)
              or else Author = ""
              or else
                (Expected_Author /= "" and then Author /= Expected_Author)
            then
               return Federated_Rejected;
            end if;

            Stabbypossum_Delete_Evidence.Probe
              (Config, ID, Existing, Evidence);
            Upsert_Action := Stabbypossum_Delete_Evidence_Helpers.Decide_Upsert
              (Evidence, Is_Create => not Replace_Canonical);
            if Upsert_Action = Stabbypossum_Delete_Evidence_Helpers.Retry_Upsert
            then
               return Federated_Retry;
            elsif Upsert_Action = Stabbypossum_Delete_Evidence_Helpers.Reject_Upsert
              or else
                (Evidence = Stabbypossum_Delete_Evidence.Evidence_Live
                 and then Expected_Author /= ""
                 and then Stabbypossum_Delete_Evidence.Owner_Of (Existing) /=
                   Expected_Author)
            then
               return Federated_Rejected;
            end if;

            if Replace_Canonical
              and then Stabbypossum_Delete_Evidence_Helpers.Preserve_Local_Canonical
                (Evidence,
                 Starts_With
                   (Stabbypossum_Delete_Evidence.Owner_Of (Existing),
                    To_String (Config.Baseurl) & "/"))
            then
               --  Internal status_update has already emitted authoritative
               --  views. A reflected network preview must neither replace
               --  full canonical content nor acquire a newer view revision.
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.federated",
                  Event => "canonical-preserved",
                  Reason => "network-update-of-local-owner",
                  File => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line => 1,
                  Site => "xulf-6a5e9e72-47c1-4d36-bc56-e3eb08b66cda",
                  Extra => Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("activity-id", String_Field (Message, "id"))
                    & Stabbypossum_Log.Field ("activity-type", Activity_Type)
                    & Stabbypossum_Log.Field ("object-id", ID)
                    & Stabbypossum_Log.Field ("object-type", Kind)
                    & Stabbypossum_Log.Field
                        ("stored-owner", Stabbypossum_Delete_Evidence.Owner_Of (Existing))
                    & Stabbypossum_Log.Field ("timeline", "federated")
                    & Stabbypossum_Log.Field ("action", "preserve-local-canonical")
                    & Stabbypossum_Log.Field ("retry", "false"),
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
            if Stabbypossum_Delete_Evidence_Helpers.Use_Existing_Canonical
              (Evidence, Replace_Canonical)
            then
               Stored_Object := Existing;
            else
               Stored_Object :=
                 Stabbypossum_Remote_Emoji_Content.Import_Remote_Emoji_Tags
                   (Config, Candidate);
            end if;
            if (Replace_Canonical
                and then not Stabbypossum_Storage.Overwrite_Object
                  (Config, ID, Stored_Object))
              or else
                (not Replace_Canonical
                 and then not Stabbypossum_Storage.Object_Exists (Config, ID)
                 and then not Stabbypossum_Storage.Add_Object
                   (Config, ID, Stored_Object))
              or else
                --  A community's message is stored, so its thread opens,
                --  but it is not the federated timeline's: communities have
                --  their own timeline, for the readers who follow them.
                (Stabbypossum_Groups.Federation.Community_Of
                   (Stabbypossum_Group_Port.For_Reader (Config, Nobody),
                    Stored_Object, Announcer) = ""
                 and then not Publish_Federated)
            then
               return Federated_Retry;
            end if;

            if Announcer /= ""
              and then not Stabbypossum_Storage.Admire_Object
                (Config, ID, Announcer, False)
            then
               return Federated_Retry;
            end if;
            return Federated_Applied;
         end Store_Content;

         function Delete_Content (ID : String) return Federated_Store_Result is
            Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
              Stabbypossum_Local_Delivery.Federated_Target (Config);
            Entry_Key : Unbounded_String;
            Lookup : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
            Reservation :
              Stabbypossum_Local_Delivery.Entry_Key_Reservation_Status;
            Records : Natural := 0;
            Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;
            Empty : constant Stabbypossum_JSON.Value := Create_Object;
            Existing : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            Evidence : Stabbypossum_Delete_Evidence.Evidence_State;
            Delete_Action : Stabbypossum_Delete_Evidence_Helpers.Delete_Action;
            Owner : constant String := Verified_Key_ID;
         begin
            if ID = "" or else Owner = "" or else Actor /= Owner then
               return Federated_Rejected;
            end if;

            Stabbypossum_Delete_Evidence.Probe
              (Config, ID, Existing, Evidence);
            Delete_Action := Stabbypossum_Delete_Evidence_Helpers.Decide_Delete
              (Evidence,
               Owner_Matches =>
                 Stabbypossum_Delete_Evidence.Owner_Of (Existing) = Owner);
            if Delete_Action = Stabbypossum_Delete_Evidence_Helpers.Retry_Delete
            then
               return Federated_Retry;
            elsif Delete_Action = Stabbypossum_Delete_Evidence_Helpers.Reject_Delete
            then
               return Federated_Rejected;
            elsif Delete_Action =
              Stabbypossum_Delete_Evidence_Helpers.Write_Delete_Evidence
              and then not Stabbypossum_Delete_Evidence.Mark_Deleted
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
            Stabbypossum_Local_Delivery.Find_Entry_Key
              (Target, ID, ID, Entry_Key, Lookup);
            if Lookup =
              Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered
            then
               Stabbypossum_Local_Delivery.Recover_Journal
                 (Target, Records, Recovery);
               if Recovery not in
                 Stabbypossum_Local_Delivery.Journal_Recovery_Ready
                 | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
               then
                  return Federated_Retry;
               end if;
               Stabbypossum_Local_Delivery.Find_Entry_Key
                 (Target, ID, ID, Entry_Key, Lookup);
            end if;
            if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Not_Found then
               Stabbypossum_Local_Delivery.Reserve_Entry_Key
                 (Target        => Target,
                  Entry_ID      => ID,
                  Object_ID     => ID,
                  Suggested_Key => Parent_Order_Key,
                  Entry_Key     => Entry_Key,
                  Status        => Reservation);
               if Reservation not in
                 Stabbypossum_Local_Delivery.Entry_Key_Reserved
                 | Stabbypossum_Local_Delivery.Entry_Key_Reservation_Reused
               then
                  return Federated_Retry;
               end if;
            elsif Lookup /= Stabbypossum_Local_Delivery.Entry_Key_Found then
               return Federated_Retry;
            end if;
            if Stabbypossum_Queue_Publisher.Publish_Local_Delivery
              (Base            => To_String (Config.Basedir),
               UID             => "",
               Parent_Job_ID   => Parent_Job_ID,
               Timeline        => Stabbypossum_Local_Delivery.Federated_Timeline,
               Operation       => Stabbypossum_Local_Delivery.Delete_Operation,
               Entry_Key       => To_String (Entry_Key),
               Mutation_Key    => Parent_Order_Key,
               Entry_ID        => ID,
               Object_ID       => ID,
               Revision        => "",
               Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
               Projection      => Empty)
            then
               return Federated_Applied;
            end if;
            return Federated_Retry;
         end Delete_Content;
      begin
         if Activity_Type = "Create" then
            return Store_Content (Object, Expected_Author => Actor);
         elsif Activity_Type = "Update" then
            return Store_Content
              (Object, Expected_Author => Actor, Replace_Canonical => True);
         elsif Activity_Type = "Delete" then
            return Delete_Content (Object_ID (Object));
         elsif Activity_Type = "Announce" then
            declare
               Requested_ID : constant String := Object_ID (Object);
               Candidate : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
               Admin : Stabbypossum_Storage.User;
               Status : Integer := 0;
            begin
               if Requested_ID = ""
                 or else Stabbypossum_Groups.Federation.Is_Relayed_Activity
                   (Object_Type (Object))
               then
                  return Federated_Rejected;
               elsif Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
                 and then Matches
                   (Object_Type (Object),
                    "Note|Article|Question|Audio|Video|Event")
               then
                  Candidate := Object;
               elsif Stabbypossum_Storage.Get_Object
                 (Config, Requested_ID, Candidate)
               then
                  null;
               elsif not Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL
                 (Requested_ID)
               then
                  --  An id we would never fetch, such as Bridgy's
                  --  bsky.brid.gy/convert/ap/at://...: refused now,
                  --  refused forever.  It was retried for half an hour,
                  --  two ERR lines a time; now the boost is let go.
                  Stabbypossum_Log.Info_XULF
                    (Context => "queue.worker",
                     Event   => "announce-skipped",
                     Reason  => "unfetchable-object",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-4a1f7c3e-9b26-4d58-a0e3-6c8d2f5b7e14",
                     Extra   =>
                       Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("object-id", Requested_ID)
                       & Stabbypossum_Log.Field ("retry", "false"));
                  return Federated_Rejected;
               elsif To_String (Config.Admin_Account) = ""
                 or else not Stabbypossum_Storage.Open_User
                   (Config, To_String (Config.Admin_Account), Admin)
               then
                  return Federated_Retry;
               else
                  Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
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
               return Store_Content (Candidate, Actor);
            end;
         end if;
         return Federated_Rejected;
      end Store_Public_Federated;
   begin
      Outcome := Stabbypossum_Spool_Helpers.Job_Succeeded;
      if Stabbypossum_JSON.Kind (Item) /= Stabbypossum_JSON.Object_Value then
         Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
         return;
      end if;

      if Type_Name = "local_delivery" then
         declare
            Timeline_Name : constant String := String_Field (Item, "timeline");
            Target : Stabbypossum_Local_Delivery.Delivery_Target;
            Data : Stabbypossum_JSON.Value := Create_Object;
            Mutation : Stabbypossum_Local_Delivery.Timeline_Mutation;
            Decode_State : Stabbypossum_Local_Delivery.Decode_Status;
            Apply_State : Stabbypossum_Local_Delivery.Apply_Status :=
              Stabbypossum_Local_Delivery.Apply_Invalid_Mutation;

            procedure Copy_Field (Name : String) is
            begin
               if Stabbypossum_JSON.Has_Field (Item, Name) then
                  Stabbypossum_JSON.Set_Field (Data, Name, Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (
                    Item,
                    Name)));
               end if;
            end Copy_Field;

            procedure Recover_And_Apply is
               Records : Natural := 0;
               Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;
            begin
               Stabbypossum_Local_Delivery.Recover_Journal
                 (Target, Records, Recovery);
               if Recovery in
                 Stabbypossum_Local_Delivery.Journal_Recovery_Ready
                 | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
               then
                  Stabbypossum_Local_Delivery.Apply
                    (Target, Mutation, Apply_State);
               elsif Recovery =
                 Stabbypossum_Local_Delivery.Journal_Recovery_Corrupt
                 or else Recovery =
                   Stabbypossum_Local_Delivery.Journal_Recovery_Bound_Exceeded
               then
                  Apply_State := Stabbypossum_Local_Delivery.Journal_Corrupt;
               else
                  Apply_State := Stabbypossum_Local_Delivery.Journal_IO_Error;
               end if;
            end Recover_And_Apply;
         begin
            if Timeline_Name = "federated" then
               Target := Stabbypossum_Local_Delivery.Federated_Target (Config);
            elsif Has_User and then Timeline_Name = "home" then
               Target := Stabbypossum_Local_Delivery.User_Target
                 (User, Stabbypossum_Local_Delivery.Home_Timeline);
            elsif Has_User and then Timeline_Name = "notifications" then
               Target := Stabbypossum_Local_Delivery.User_Target
                 (User, Stabbypossum_Local_Delivery.Notifications_Timeline);
            elsif Has_User and then Timeline_Name = "groups" then
               Target := Stabbypossum_Local_Delivery.User_Target
                 (User, Stabbypossum_Local_Delivery.Groups_Timeline);
            elsif Has_User and then Timeline_Name = "authored" then
               Target := Stabbypossum_Local_Delivery.User_Target
                 (User, Stabbypossum_Local_Delivery.Authored_Timeline);
            else
               --  A delivery to a timeline this release does not have
               --  stops in terminal; it must say so, or it vanishes.
               Stabbypossum_Log.Error_XULF
                 (Context => "local-delivery.worker", Event => "rejected",
                  Reason => "unknown-timeline",
                  File => "src/activitypub/stabbypossum_queue_worker.adb", Line => 1,
                  Site => "xulf-7d2e9b14-6a3f-4c58-b1e0-93f4a2c6d871",
                  Extra => Stabbypossum_Log.Field
                      ("timeline", (if Timeline_Name = "" then "n/a" else Timeline_Name))
                    & Stabbypossum_Log.Field ("has-user", Boolean'Image (Has_User))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "timeline,has-user,retry");
               Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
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
            --  A mute is one reader's preference, so it is honoured
            --  where the reader is known and nowhere earlier: the
            --  payload arrives, is validated, and is simply not written
            --  into this timeline.  Another reader wants the same
            --  message, and gets it.
            --
            --  A block is not here -- that one refuses and severs, and
            --  validation stops it before it is ever expanded.
            if Has_User and then Muted_Author (User, Item) then
               Stabbypossum_Log.Debug_XULF
                 (Context => "local-delivery.mute",
                  Event   => "skipped",
                  Reason  => "reader-muted-author",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-4f1b62a7-08de-4c35-9b21-7ca50e6d3b84",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("timeline", Timeline_Name)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,timeline,retry");
               Outcome := Stabbypossum_Spool_Helpers.Job_Succeeded;
               return;
            end if;

            Stabbypossum_Local_Delivery.Decode_Mutation
              (Target, Data, Mutation, Decode_State);
            if Decode_State /= Stabbypossum_Local_Delivery.Decode_OK then
               Outcome :=
                 (if Decode_State =
                       Stabbypossum_Local_Delivery.Decode_Operational_Error
                  then Stabbypossum_Spool_Helpers.Transient_Error
                  else Stabbypossum_Spool_Helpers.Invalid_Job);
            else
               Stabbypossum_Local_Delivery.Apply
                 (Target, Mutation, Apply_State);
               if Apply_State =
                 Stabbypossum_Local_Delivery.Journal_Not_Recovered
               then
                  Recover_And_Apply;
               end if;

               case Apply_State is
                  when Stabbypossum_Local_Delivery.Mutation_Applied
                     | Stabbypossum_Local_Delivery.Mutation_Replayed
                     | Stabbypossum_Local_Delivery.Mutation_Stale =>
                     Outcome := Stabbypossum_Spool_Helpers.Job_Succeeded;
                  when Stabbypossum_Local_Delivery.Mutation_Conflict
                     | Stabbypossum_Local_Delivery.Apply_Invalid_Target
                     | Stabbypossum_Local_Delivery.Apply_Invalid_Mutation
                     | Stabbypossum_Local_Delivery.Journal_Corrupt
                     | Stabbypossum_Local_Delivery.Timeline_Corrupt =>
                     Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
                  when Stabbypossum_Local_Delivery.Journal_Not_Recovered
                     | Stabbypossum_Local_Delivery.Journal_IO_Error
                     | Stabbypossum_Local_Delivery.Timeline_IO_Error =>
                     Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
               end case;
            end if;

            --  A mutation that did not land says which status stopped it:
            --  a retry or a quarantine is visible at the production level.
            declare
               Reason : constant String :=
                 (if Decode_State /= Stabbypossum_Local_Delivery.Decode_OK
                  then "decode-rejected"
                  elsif Outcome = Stabbypossum_Spool_Helpers.Job_Succeeded
                  then "mutation-durable"
                  elsif Outcome = Stabbypossum_Spool_Helpers.Transient_Error
                  then "mutation-retry"
                  else "mutation-quarantined");
               Extra : constant String :=
                 Stabbypossum_Log.Field ("timeline", Timeline_Name)
                 & Stabbypossum_Log.Field
                   ("uid", (if Has_User then To_String (User.UID) else "n/a"))
                 & Stabbypossum_Log.Field
                   ("decode-status",
                    Stabbypossum_Local_Delivery.Decode_Status'Image
                      (Decode_State))
                 & Stabbypossum_Log.Field
                   ("apply-status",
                    Stabbypossum_Local_Delivery.Apply_Status'Image (Apply_State))
                 & Stabbypossum_Log.Field
                   ("retry",
                    (if Outcome = Stabbypossum_Spool_Helpers.Transient_Error
                     then "true" else "false"));
               Required : constant String :=
                 "timeline,uid,decode-status,apply-status,retry";
            begin
               if Outcome = Stabbypossum_Spool_Helpers.Job_Succeeded then
                  Stabbypossum_Log.Debug_XULF
                    (Context => "local-delivery.worker",
                     Event   => "mutation-result",
                     Reason  => Reason,
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-a29f137a-34c0-46ad-a4b4-f917f4763a67",
                     Extra   => Extra,
                     Required_Fields => Required);
               else
                  Stabbypossum_Log.Warn_XULF
                    (Context => "local-delivery.worker",
                     Event   => "mutation-result",
                     Reason  => Reason,
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-a29f137a-34c0-46ad-a4b4-f917f4763a67",
                     Extra   => Extra,
                     Required_Fields => Required);
               end if;
            end;
         end;

         Count := Count + 1;
         return;
      elsif Type_Name = "message" and then Has_User then
         declare
            Current_Marker : constant String :=
              Stabbypossum_Local_Delivery_Emission_Helpers
                .Pending_Status_Update_Field;
            Marker_Present : constant Boolean :=
              Stabbypossum_Legacy_Fields.Has (Message, Current_Marker);
            Marker_Name : constant String :=
              (if Stabbypossum_JSON.Kind (Message) = Stabbypossum_JSON.Object_Value
                 and then not Stabbypossum_JSON.Has_Field (Message, Current_Marker)
               then Stabbypossum_Legacy_Fields.Legacy (Current_Marker)
               else Current_Marker);
            Marker : constant Stabbypossum_JSON.Value :=
              (if Marker_Present
               then Stabbypossum_JSON.Get (Message, Marker_Name)
               else Stabbypossum_JSON.Create_Null);
            Marker_Valid : constant Boolean :=
              Stabbypossum_JSON.Kind (Marker) = Stabbypossum_JSON.String_Value
              and then String'(Stabbypossum_JSON.Get (Marker)) =
                Stabbypossum_Local_Delivery_Emission_Helpers
                  .Pending_Status_Update_Value;
            Object : constant Stabbypossum_JSON.Value :=
              Object_Field (Message, "object");
            ID : constant String := Object_ID (Object);
            Action : constant
              Stabbypossum_Local_Delivery_Emission_Helpers
                .Pending_Status_Update_Action :=
                  Stabbypossum_Local_Delivery_Emission_Helpers
                    .Decide_Pending_Status_Update
                      (Field_Present           => Marker_Present,
                       Envelope_Is_Internal     =>
                         Envelope_Source =
                           Stabbypossum_Spool_Envelope_Helpers.Internal_Source,
                       Field_Value_Is_Valid    => Marker_Valid,
                       Activity_Is_Update      =>
                         String_Field (Message, "type") = "Update",
                       Activity_Actor_Is_Owner =>
                         String_Field (Message, "actor") =
                           To_String (User.Actor),
                       Activity_ID_Is_Local    =>
                         Is_Message_Mine (User, Object_ID (Message)),
                       Object_Is_Status        =>
                         Object_Type (Object) in
                           "Note" | "Article" | "Question" | "Audio"
                             | "Video" | "Event",
                       Object_Is_Owned         =>
                         Attributed_To (Object) = To_String (User.Actor),
                       Object_ID_Is_Local      =>
                         Is_Message_Mine (User, ID));
            Prepared : Stabbypossum_JSON.Value := Copy_JSON (Message);
            OK : Boolean := False;
         begin
            if Action =
              Stabbypossum_Local_Delivery_Emission_Helpers
                .Reject_Pending_Status_Update
            then
               Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
               Stabbypossum_Log.Error_XULF
                 (Context => "queue.pending-status-update",
                  Event   => "rejected",
                  Reason  => "invalid-trusted-update-shape",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field
                      ("activity-type", String_Field (Message, "type"))
                    & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
                    & Stabbypossum_Log.Field ("object-id", ID)
                    & Stabbypossum_Log.Field ("retry", "false"));
            elsif Action =
              Stabbypossum_Local_Delivery_Emission_Helpers
                .Apply_Pending_Status_Update
            then
               --  The producer persisted the complete Update before the HTTP
               --  request returned.  Apply canonical storage and every
               --  dependent projection inline, in this user FIFO position,
               --  before acknowledging the parent Message job.
               Stabbypossum_JSON.Unset_Field
                 (Prepared,
                  Stabbypossum_Local_Delivery_Emission_Helpers
                    .Pending_Status_Update_Field);
               Stabbypossum_JSON.Unset_Field
                 (Prepared,
                  Stabbypossum_Legacy_Fields.Legacy
                    (Stabbypossum_Local_Delivery_Emission_Helpers
                       .Pending_Status_Update_Field));

               if not Stabbypossum_Storage.Overwrite_Object
                 (Config, ID, Object)
               then
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
                  Stabbypossum_Log.Error_XULF
                    (Context => "queue.pending-status-update",
                     Event   => "deferred",
                     Reason  => "canonical-overwrite-failed",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
                       & Stabbypossum_Log.Field ("object-id", ID)
                       & Stabbypossum_Log.Field ("retry", "true"));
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
                        Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
                     end if;

                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.pending-status-update",
                        Event   => (if OK then "applied" else "deferred"),
                        Reason  =>
                          (if OK then "ordered-inline-delivery-complete"
                           else "ordered-inline-delivery-failed"),
                        File    => "src/activitypub/stabbypossum_queue_worker.adb",
                        Line    => 1,
                        Site    =>
                          "xulf-ec3abea2-7ab8-495a-bb16-ab3ef57cae0d",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field
                            ("activity-id", Object_ID (Message))
                          & Stabbypossum_Log.Field ("object-id", ID)
                          & Stabbypossum_Log.Field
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
                    Stabbypossum_Spool_Envelope_Helpers.Internal_Source);

               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.message",
                  Event   => "result",
                  Reason  => "local-message-fanout",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-5c9096f5-50c3-43db-bf9a-823d60ce9603",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "fanout-local-message")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                    & Stabbypossum_Log.Field
                      ("activity-type", String_Field (Message, "type"))
                    & Stabbypossum_Log.Field
                      ("activity-id", Object_ID (Message))
                    & Stabbypossum_Log.Field
                      ("object-id", Object_ID (Object))
                    & Stabbypossum_Log.Field
                      ("object-type", Object_Type (Object))
                    & Stabbypossum_Log.Field
                      ("fanout-ok", (if OK then "true" else "false"))
                    & Stabbypossum_Log.Field
                      ("retry", (if OK then "false" else "true")),
                  Required_Fields =>
                    "action,uid,actor,activity-type,activity-id,object-id,"
                    & "object-type,fanout-ok,retry");

               if not OK then
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
                  Stabbypossum_Log.Error_XULF
                    (Context => "queue.message",
                     Event   => "fanout-failed",
                     Reason  => "local-message-fanout-failed",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "fanout-local-message")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                       & Stabbypossum_Log.Field
                         ("activity-type", String_Field (Message, "type"))
                       & Stabbypossum_Log.Field
                         ("activity-id", Object_ID (Message))
                       & Stabbypossum_Log.Field ("retry", "true"));
               end if;
            end if;
         end;

         Count := Count + 1;
         return;
      elsif Type_Name = "actor_refresh" and then Has_User then
         declare
            Refresh_Actor : constant String := String_Field (Item, "actor");
            Actor_Object  : Stabbypossum_JSON.Value;
            Status : Integer;
         begin
            if Refresh_Actor = "" then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.actor-refresh",
                  Event   => "skipped",
                  Reason  => "missing-actor",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 7665,
                  Site    => "xulf-d116c7e1-cb19-5c67-89f7-90f8bd51ce46",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "actor-refresh")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,uid,retry");
            elsif Stabbypossum_Storage.Actor_Failure
              (Config, Refresh_Actor, 0) = -1
            then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.actor-refresh",
                  Event   => "skipped",
                  Reason  => "actor-marked-broken",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 7677,
                  Site    => "xulf-4ec6bdf7-b7de-569f-9f13-2dec673b74c5",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "actor-refresh")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Refresh_Actor)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,uid,actor,retry");
            --  A placeholder is never fresh: it is there because the real
            --  actor was never fetched, and this is what fetches it.
            elsif Stabbypossum_Storage.Object_Age_Seconds
              (Config, Refresh_Actor) < 3600.0
              and then not Stabbypossum_Storage.Is_Placeholder_Actor
                (Config, Refresh_Actor)
            then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.actor-refresh",
                  Event   => "skipped",
                  Reason  => "actor-cache-fresh",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 7690,
                  Site    => "xulf-cd918788-10ef-55d7-8f21-306c66daf67e",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "actor-refresh")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Refresh_Actor)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,uid,actor,retry");
            else
               Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
                 (Config, User, Refresh_Actor, Actor_Object);

               if Status >= 200 and then Status <= 299 then
                  Actor_Object :=
                    Stabbypossum_S2S_HTTP.Actor_Get_Collections
                      (Config, User, Actor_Object, Throttle => True);

                  if not Stabbypossum_Storage.Overwrite_Object
                    (Config, Refresh_Actor, Actor_Object)
                  then
                     Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
                     Stabbypossum_Log.Error_XULF
                       (Context => "queue.actor-refresh",
                        Event   => "overwrite-failed",
                        Reason  => "actor-overwrite-failed",
                        File    => "src/activitypub/stabbypossum_queue_worker.adb",
                        Line    => 7711,
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "actor-refresh")
                          & Stabbypossum_Log.Field
                            ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Refresh_Actor)
                          & Stabbypossum_Log.Field ("status", Status)
                          & Stabbypossum_Log.Field ("retry", "true"));
                  end if;

                  declare
                     Ignored_Actor : constant Integer :=
                       Stabbypossum_Storage.Actor_Failure
                         (Config, Refresh_Actor, 2);
                  begin
                     null;
                  end;

                  Stabbypossum_Log.Debug_XULF
                    (Context => "queue.actor-refresh",
                     Event   => "updated",
                     Reason  => "actor-refresh-success",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 7728,
                     Site    => "xulf-7268578f-0ccd-56fb-aa14-4afc14108bb7",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "actor-refresh")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Refresh_Actor)
                       & Stabbypossum_Log.Field ("status", Status)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields => "action,uid,actor,status,retry");
               else
                  Stabbypossum_Log.Warn_XULF
                    (Context => "queue.actor-refresh",
                     Event   => "failed",
                     Reason  => "actor-fetch-status",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 7738,
                     Site    => "xulf-f87c2a48-453c-5e81-8b6d-7199da3cd763",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "actor-refresh")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Refresh_Actor)
                       & Stabbypossum_Log.Field ("status", Status)
                       & Stabbypossum_Log.Field
                         ("retry", (if Status in 401 | 403 | 404 | 410
                                    then "false"
                                    else "true")),
                     Required_Fields => "action,uid,actor,status,retry");

                  if Status = 404 or else Status = 410 then
                     Outcome := Stabbypossum_Spool_Helpers.Permanent_Error;
                     declare
                        Ignored_Actor : constant Integer :=
                          Stabbypossum_Storage.Actor_Failure
                            (Config, Refresh_Actor, 1);
                     begin
                        null;
                     end;
                  else
                     --  A server that refuses to show us the actor says
                     --  the same thing an hour later: the next refresh
                     --  asks again, this one stops.
                     Outcome :=
                       (if Status = 401 or else Status = 403
                        then Stabbypossum_Spool_Helpers.Permanent_Error
                        else Stabbypossum_Spool_Helpers.Transient_Error);
                     declare
                        Ignored_Actor : constant Integer :=
                          Stabbypossum_Storage.Actor_Failure
                            (Config, Refresh_Actor, 2);
                        Ignored_Touch : constant Boolean :=
                          Stabbypossum_Storage.Object_Touch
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
            Data : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            Status : Integer := 0;
            Deliver_Home : constant Boolean := Boolean_Field (Item, "deliver_home");
            Initial_Object : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            Initial_Evidence : Stabbypossum_Delete_Evidence.Evidence_State :=
              Stabbypossum_Delete_Evidence.Evidence_Absent;
            Initial_Action : Stabbypossum_Delete_Evidence_Helpers.Upsert_Action;

            function Content_Is_Valid return Boolean is
              (Stabbypossum_JSON.Kind (Data) = Stabbypossum_JSON.Object_Value
               and then Object_ID (Data) = Target
               and then Matches
                 (Object_Type (Data), "Note|Article|Question|Audio|Video|Event")
               and then Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                 (Attributed_To (Data)));

            function Publish_Requested_Home
              return Stabbypossum_Spool_Helpers.Job_Result
            is
               package Policy renames Stabbypossum_Requested_Content_Helpers;
               use type Policy.Delivery_Action;
               Valid : constant Boolean := Content_Is_Valid;
               Projection : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
               Action : Policy.Delivery_Action;
               Home : constant Stabbypossum_Local_Delivery.Delivery_Target :=
                 Stabbypossum_Local_Delivery.User_Target
                   (User, Stabbypossum_Local_Delivery.Home_Timeline);
               Key : Unbounded_String;
               Lookup : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
               Reservation :
                 Stabbypossum_Local_Delivery.Entry_Key_Reservation_Status;
               Records : Natural := 0;
               Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;
            begin
               if Deliver_Home and then Valid then
                  Projection := Stabbypossum_Status_Projection.Timeline.For_Timeline
                    (Config, User, Data);
               end if;
               Action := Policy.Decide
                 (Deliver_Home, Valid, Stabbypossum_JSON.Kind (Projection) = Stabbypossum_JSON.Object_Value);
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.object-request",
                  Event => "local-delivery-decision",
                  Reason => "explicit-import-home-policy",
                  File => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line => 1,
                  Site => "xulf-4adfa2a3-8cc8-4d6e-925e-bfe398ca82e6",
                  Extra =>
                    Stabbypossum_Log.Field ("action", Action'Image)
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("object-id", Target)
                    & Stabbypossum_Log.Field ("deliver-home", Boolean'Image (Deliver_Home))
                    & Stabbypossum_Log.Field ("content-valid", Boolean'Image (Valid))
                    & Stabbypossum_Log.Field ("parent-logical-id", Parent_Job_ID)
                    & Stabbypossum_Log.Field ("parent-order", Parent_Order_Key)
                    & Stabbypossum_Log.Field
                      ("retry", Boolean'Image (Action = Policy.Retry_Projection)),
                  Required_Fields => "action,uid,object-id,deliver-home,content-valid,"
                    & "parent-logical-id,parent-order,retry");
               case Action is
                  when Policy.Refresh_Only =>
                     return Stabbypossum_Spool_Helpers.Job_Succeeded;
                  when Policy.Reject_Content =>
                     return Stabbypossum_Spool_Helpers.Invalid_Job;
                  when Policy.Retry_Projection =>
                     return Stabbypossum_Spool_Helpers.Transient_Error;
                  when Policy.Publish_Home =>
                     null;
               end case;
               declare
                  Current : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
                  Evidence : Stabbypossum_Delete_Evidence.Evidence_State;
               begin
                  Stabbypossum_Delete_Evidence.Probe
                    (Config, Target, Current, Evidence);
                  if Evidence =
                    Stabbypossum_Delete_Evidence.Evidence_Lookup_Error
                    or else Evidence = Stabbypossum_Delete_Evidence.Evidence_Absent
                  then
                     return Stabbypossum_Spool_Helpers.Transient_Error;
                  elsif Evidence =
                    Stabbypossum_Delete_Evidence.Evidence_Deleted
                  then
                     return Stabbypossum_Spool_Helpers.Invalid_Job;
                  elsif Stabbypossum_Delete_Evidence.Owner_Of (Current) /=
                    Attributed_To (Data)
                  then
                     return Stabbypossum_Spool_Helpers.Invalid_Job;
                  end if;
               end;
               Stabbypossum_Local_Delivery.Find_Entry_Key
                 (Home, Target, Target, Key, Lookup);
               if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered then
                  Stabbypossum_Local_Delivery.Recover_Journal
                    (Home, Records, Recovery);
                  if Recovery not in Stabbypossum_Local_Delivery.Journal_Recovery_Ready
                    | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
                  then
                     return Stabbypossum_Spool_Helpers.Transient_Error;
                  end if;
                  Stabbypossum_Local_Delivery.Find_Entry_Key
                    (Home, Target, Target, Key, Lookup);
               end if;
               if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Not_Found then
                  Stabbypossum_Local_Delivery.Reserve_Entry_Key
                    (Target        => Home,
                     Entry_ID      => Target,
                     Object_ID     => Target,
                     Suggested_Key => Parent_Order_Key,
                     Entry_Key     => Key,
                     Status        => Reservation);
                  if Reservation not in
                    Stabbypossum_Local_Delivery.Entry_Key_Reserved
                    | Stabbypossum_Local_Delivery.Entry_Key_Reservation_Reused
                  then
                     return Stabbypossum_Spool_Helpers.Transient_Error;
                  end if;
               elsif Lookup /= Stabbypossum_Local_Delivery.Entry_Key_Found then
                  return Stabbypossum_Spool_Helpers.Transient_Error;
               end if;
               if Stabbypossum_Queue_Publisher.Publish_Local_Delivery
                 (Base => To_String (Config.Basedir), UID => To_String (User.UID),
                  Parent_Job_ID => Parent_Job_ID,
                  Timeline => Stabbypossum_Local_Delivery.Home_Timeline,
                  Operation => Stabbypossum_Local_Delivery.Upsert_Operation,
                  Entry_Key => To_String (Key), Mutation_Key => Parent_Order_Key,
                  Entry_ID => Target, Object_ID => Target,
                  Revision => Stabbypossum_Status_Projection.Revision (Projection),
                  Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
                  Projection => Projection)
               then
                  return Stabbypossum_Spool_Helpers.Job_Succeeded;
               end if;
               return Stabbypossum_Spool_Helpers.Transient_Error;
            end Publish_Requested_Home;

            function Admit_Fetched_Content
              return Stabbypossum_Spool_Helpers.Job_Result
            is
               Current : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
               Evidence : Stabbypossum_Delete_Evidence.Evidence_State;
               Action : Stabbypossum_Delete_Evidence_Helpers.Upsert_Action;
               Initial_Owner : constant String :=
                 Stabbypossum_Delete_Evidence.Owner_Of (Initial_Object);
               Fetched_Owner : constant String := Attributed_To (Data);
            begin
               if not Content_Is_Valid then
                  return Stabbypossum_Spool_Helpers.Invalid_Job;
               end if;

               --  The network fetch is an asynchronous boundary.  Probe
               --  again immediately before canonical storage so a Delete
               --  which won the race remains authoritative.
               Stabbypossum_Delete_Evidence.Probe
                 (Config, Target, Current, Evidence);
               Action := Stabbypossum_Delete_Evidence_Helpers.Decide_Upsert
                 (Evidence,
                  Is_Create =>
                    Initial_Evidence =
                      Stabbypossum_Delete_Evidence.Evidence_Absent);
               if Action = Stabbypossum_Delete_Evidence_Helpers.Retry_Upsert then
                  return Stabbypossum_Spool_Helpers.Transient_Error;
               elsif Action =
                 Stabbypossum_Delete_Evidence_Helpers.Reject_Upsert
               then
                  return Stabbypossum_Spool_Helpers.Invalid_Job;
               elsif Evidence = Stabbypossum_Delete_Evidence.Evidence_Live then
                  if Stabbypossum_Delete_Evidence.Owner_Of (Current) /=
                    Fetched_Owner
                  then
                     return Stabbypossum_Spool_Helpers.Invalid_Job;
                  elsif Initial_Evidence =
                    Stabbypossum_Delete_Evidence.Evidence_Absent
                  then
                     --  Another worker stored the object while this process
                     --  fetched it.  Keep that canonical winner.
                     Data := Current;
                  elsif Initial_Owner = "" or else Initial_Owner /= Fetched_Owner
                  then
                     return Stabbypossum_Spool_Helpers.Invalid_Job;
                  elsif Stabbypossum_Delete_Evidence_Helpers.Preserve_Local_Canonical
                    (Evidence,
                     Starts_With
                       (Stabbypossum_Delete_Evidence.Owner_Of (Current),
                        To_String (Config.Baseurl) & "/"))
                  then
                     Data := Current;
                  elsif not Stabbypossum_Storage.Overwrite_Object
                    (Config, Target, Data)
                  then
                     return Stabbypossum_Spool_Helpers.Transient_Error;
                  end if;
               elsif Initial_Evidence =
                 Stabbypossum_Delete_Evidence.Evidence_Live
               then
                  --  A previously live canonical disappeared without durable
                  --  delete evidence.  Retrying is safer than recreating it.
                  return Stabbypossum_Spool_Helpers.Transient_Error;
               elsif not Stabbypossum_Storage.Add_Object (Config, Target, Data)
               then
                  return Stabbypossum_Spool_Helpers.Transient_Error;
               end if;

               return Publish_Requested_Home;
            end Admit_Fetched_Content;
         begin
            if Target = "" then
               Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.object-request",
                  Event   => "skipped",
                  Reason  => "missing-object",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 7788,
                  Site    => "xulf-bb48626e-458b-5e80-a024-9563652530e2",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "object-request")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,uid,retry");
            else
               Stabbypossum_Delete_Evidence.Probe
                 (Config, Target, Initial_Object, Initial_Evidence);
               Initial_Action := Stabbypossum_Delete_Evidence_Helpers.Decide_Upsert
                 (Initial_Evidence,
                  Is_Create =>
                    Initial_Evidence =
                      Stabbypossum_Delete_Evidence.Evidence_Absent);

               if Initial_Action =
                 Stabbypossum_Delete_Evidence_Helpers.Retry_Upsert
               then
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
               elsif Initial_Action =
                 Stabbypossum_Delete_Evidence_Helpers.Reject_Upsert
               then
                  Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
               elsif (Deliver_Home
                      or else Stabbypossum_Delete_Evidence_Helpers.Preserve_Local_Canonical
                        (Initial_Evidence,
                         Starts_With
                           (Stabbypossum_Delete_Evidence.Owner_Of (Initial_Object),
                            To_String (Config.Baseurl) & "/")))
                 and then Initial_Evidence =
                   Stabbypossum_Delete_Evidence.Evidence_Live
               then
                  Data := Initial_Object;
                  Status := 200;
                  Outcome := Publish_Requested_Home;
               else
                  Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
                    (Config, User, Target, Data);
                  if Status >= 200 and then Status <= 299 then
                     Outcome := Admit_Fetched_Content;
                  else
                     --  Refused or gone is an answer, as for a boost:
                     --  asking again for hours does not change it.
                     Outcome :=
                       (if Status in 401 | 403 | 404 | 410
                        then Stabbypossum_Spool_Helpers.Permanent_Error
                        else Stabbypossum_Spool_Helpers.Transient_Error);
                  end if;
               end if;

               if Status >= 200 and then Status <= 299 then
                  Stabbypossum_Log.Debug_XULF
                    (Context => "queue.object-request",
                     Event   =>
                       (if Outcome = Stabbypossum_Spool_Helpers.Job_Succeeded
                        then "updated"
                        elsif Outcome = Stabbypossum_Spool_Helpers.Invalid_Job
                        then "rejected"
                        else "deferred"),
                     Reason  =>
                       (if Outcome = Stabbypossum_Spool_Helpers.Job_Succeeded
                        then "object-request-success"
                        elsif Outcome = Stabbypossum_Spool_Helpers.Invalid_Job
                        then "invalid-requested-content"
                        else "local-delivery-not-durable"),
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 7817,
                     Site    => "xulf-1b545ed5-c408-57e4-b643-0ede8291704f",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "object-request")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("object-id", Target)
                       & Stabbypossum_Log.Field ("status", Status)
                       & Stabbypossum_Log.Field
                         ("retry",
                          Boolean'Image
                            (Outcome =
                               Stabbypossum_Spool_Helpers.Transient_Error)),
                     Required_Fields => "action,uid,object-id,status,retry");
               elsif Status /= 0 then
                  --  The only line that says which object and why: an
                  --  exhausted job names neither.
                  Stabbypossum_Log.Warn_XULF
                    (Context => "queue.object-request",
                     Event   => "failed",
                     Reason  => "object-fetch-status",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 7827,
                     Site    => "xulf-7eb98da1-2ba9-56ac-84f4-0f8d2d80b33c",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "object-request")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("object-id", Target)
                       & Stabbypossum_Log.Field ("status", Status)
                       & Stabbypossum_Log.Field
                         ("retry",
                          (if Outcome = Stabbypossum_Spool_Helpers.Transient_Error
                           then "true" else "false")),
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
            Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.question",
               Event   => "close-failed",
               Reason  => "close-question-update-failed",
               File    => "src/activitypub/stabbypossum_queue_worker.adb",
               Line    => 7850,
               Site    => "xulf-cc2aa6bf-70f3-542e-9672-e31a6c58d3ef",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "close-question")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field
                   ("object-id", String_Field (Item, "message"))
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "action,uid,object-id,retry");
         end if;

         Count := Count + 1;
         return;
      elsif Type_Name = "scheduled" and then Has_User then
         declare
            use type Stabbypossum_FS_Helpers.Path_Probe_Status;
            use Stabbypossum_Queue_Worker_Helpers;
            ID : constant String := String_Field (Item, "message");
            Object : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            Schedule_State : constant Stabbypossum_FS_Helpers.Path_Probe_Status :=
              (if ID = "" then Stabbypossum_FS_Helpers.Probe_Indeterminate
               else Stabbypossum_Storage.Probe_Scheduled_Object (User, ID));
            Canonical_Read : constant Boolean :=
              Schedule_State = Stabbypossum_FS_Helpers.Probe_Present
              and then Stabbypossum_Storage.Get_Object (Config, ID, Object);
            Action : constant Scheduled_Content_Action :=
              Decide_Scheduled_Content
                (Has_Object_ID => ID /= "",
                 Schedule_State => Schedule_State,
                 Canonical_Read => Canonical_Read,
                 Owned_Status =>
                   Object_Type (Object) in
                     "Note" | "Article" | "Question" | "Audio" | "Video" | "Event"
                   and then Attributed_To (Object) = To_String (User.Actor)
                   and then Is_Message_Mine (User, ID));
         begin
            case Action is
               when Reject_Scheduled_Content =>
                  Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
               when Acknowledge_Cancelled_Content =>
                  Outcome := Stabbypossum_Spool_Helpers.Job_Succeeded;
               when Retry_Scheduled_Content =>
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
               when Deliver_Scheduled_Content =>
                  --  Complete the content effects at this FIFO position.
                  --  Creating a later Message child lets a queued
                  --  Delete run before the older scheduled publication.
                  if not Process_User_Message
                    (Config, User, Msg_Create (User, Object),
                     Parent_Job_ID, Parent_Order_Key, False)
                  then
                     Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
                  end if;
                  if Outcome = Stabbypossum_Spool_Helpers.Job_Succeeded
                    and then not Stabbypossum_Storage.Delete_Scheduled_Object
                      (User, ID)
                  then
                     Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
                  end if;
            end case;
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.scheduled",
               Event => "result",
               Reason => Scheduled_Content_Action'Image (Action),
               File => "src/activitypub/stabbypossum_queue_worker.adb",
               Line => 1,
               Site => "xulf-3af6c6e4-1fbe-4d62-a2d0-e970b9c8e82d",
               Extra => Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("object-id", ID)
                 & Stabbypossum_Log.Field ("parent-id", Parent_Job_ID)
                 & Stabbypossum_Log.Field ("order-key", Parent_Order_Key)
                 & Stabbypossum_Log.Field
                   ("schedule-state",
                    Stabbypossum_FS_Helpers.Path_Probe_Status'Image (Schedule_State))
                 & Stabbypossum_Log.Field
                   ("outcome", Stabbypossum_Spool_Helpers.Job_Result'Image (Outcome))
                 & Stabbypossum_Log.Field
                   ("retry",
                    (if Outcome = Stabbypossum_Spool_Helpers.Transient_Error
                     then "true" else "false")),
               Required_Fields =>
                 "uid,object-id,parent-id,order-key,schedule-state,outcome,retry");
            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "verify_links" and then Has_User then
         if not Stabbypossum_Queue_Webmention.Verify_Links (User) then
            Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.verify-links",
               Event   => "update-failed",
               Reason  => "verify-links-failed",
               File    => "src/activitypub/stabbypossum_queue_worker.adb",
               Line    => 7865,
               Site    => "xulf-3e72e925-0c38-57a9-9103-4fdcce36f349",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "verify-links")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "action,uid,actor,retry");
         end if;

         Count := Count + 1;
         return;
      elsif Type_Name = "notify_webhook" and then Has_User then
         declare
            Webhook : constant String :=
              String_Field (User_Config (User), "notify_webhook");
            Status : Integer := 0;
            Result : Stabbypossum_S2S_HTTP.HTTP_Result;
         begin
            if Stabbypossum_String_Helpers.Is_HTTP_URL (Webhook) then
               Result := Stabbypossum_S2S_HTTP.Plain_Post_JSON
                 (Webhook,
                  Stabbypossum_JSON.Write (Message),
                  6.0);
               Status := Result.Status;

               if Status < 200 or else Status > 299 then
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
               end if;
            end if;

            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "collect_outbox" and then Has_User then
         if not Collect_Outbox
           (Config, User, String_Field (Item, "message"),
            Parent_Job_ID, Parent_Order_Key)
         then
            Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
         end if;
         Count := Count + 1;
         return;
      elsif Type_Name = "account_import" and then Has_User then
         if Stabbypossum_Account_Lists.Import_Line
           (Config, User,
            Operation => String_Field (Item, "operation"),
            Account   => String_Field (Item, "account"),
            Batch     => String_Field (Item, "batch"))
           = Stabbypossum_Account_Lists.Retry
         then
            Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
         end if;
         Count := Count + 1;
         return;
      elsif Type_Name = "collect_replies" and then Has_User then
         if not Collect_Replies
           (Config, User, String_Field (Item, "message"),
            Parent_Job_ID, Parent_Order_Key)
         then
            Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
         end if;
         Count := Count + 1;
         return;
      elsif Type_Name = "webmention" then
         declare
            Source  : constant String := String_Field (Message, "id");
            Content : constant String := String_Field (Message, "content");
         begin
            Stabbypossum_Queue_Webmention.Process (Source, Content);

            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "rss_hashtag_poll" then
         RSS_Poll_Hashtags (Config);

         Count := Count + 1;
         return;
      elsif Type_Name = "purge" then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.maintenance",
            Event   => "started",
            Reason  => "purge-start",
            File    => "src/activitypub/stabbypossum_queue_worker.adb",
            Line    => 8193,
            Extra   =>
              Stabbypossum_Log.Field ("action", "purge")
              & Stabbypossum_Log.Field ("basedir", To_String (Config.Basedir))
              & Stabbypossum_Log.Field ("retry", "false"));
         if not Stabbypossum_Spool_Retention.Purge_Folder
           (Config, Stabbypossum_Spool_Helpers.V2_Terminal,
            Config.Spool_Terminal_Retention_Days) then
            Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
            Stabbypossum_Log.Error_XULF
              (Context => "queue.maintenance",
               Event   => "failed",
               Reason  => "spool-terminal-purge-failed",
               File    => "src/activitypub/stabbypossum_queue_worker.adb",
               Line    => 1,
               Site    => "xulf-2e7a9c15-6b3d-4f80-a1c4-9d5e7f3b8a62",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "purge")
                 & Stabbypossum_Log.Field ("basedir", To_String (Config.Basedir))
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "action,basedir,retry");
         end if;
         if not Stabbypossum_Storage.Purge_All (Config) then
            Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
            Stabbypossum_Log.Error_XULF
              (Context => "queue.maintenance",
               Event   => "failed",
               Reason  => "purge-failed",
               File    => "src/activitypub/stabbypossum_queue_worker.adb",
               Line    => 8195,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "purge")
                 & Stabbypossum_Log.Field ("basedir", To_String (Config.Basedir))
                 & Stabbypossum_Log.Field ("retry", "true"));
         end if;
         Stabbypossum_Log.Info_XULF
           (Context => "queue.maintenance",
            Event   => "finished",
            Reason  => "purge-end",
            File    => "src/activitypub/stabbypossum_queue_worker.adb",
            Line    => 8197,
            Extra   =>
              Stabbypossum_Log.Field ("action", "purge")
              & Stabbypossum_Log.Field ("basedir", To_String (Config.Basedir))
              & Stabbypossum_Log.Field ("retry", "false"));

         Count := Count + 1;
         return;
      elsif Type_Name = "fsck" then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.maintenance",
            Event   => "started",
            Reason  => "fsck-start",
            File    => "src/activitypub/stabbypossum_queue_worker.adb",
            Line    => 8202,
            Extra   =>
              Stabbypossum_Log.Field ("action", "fsck")
              & Stabbypossum_Log.Field ("basedir", To_String (Config.Basedir))
              & Stabbypossum_Log.Field ("retry", "false"));
         if not Stabbypossum_Storage.Data_Fsck (Config) then
            Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
            Stabbypossum_Log.Error_XULF
              (Context => "queue.maintenance",
               Event   => "failed",
               Reason  => "fsck-failed",
               File    => "src/activitypub/stabbypossum_queue_worker.adb",
               Line    => 8204,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "fsck")
                 & Stabbypossum_Log.Field ("basedir", To_String (Config.Basedir))
                 & Stabbypossum_Log.Field ("retry", "true"));
         end if;
         Stabbypossum_Log.Info_XULF
           (Context => "queue.maintenance",
            Event   => "finished",
            Reason  => "fsck-end",
            File    => "src/activitypub/stabbypossum_queue_worker.adb",
            Line    => 8206,
            Extra   =>
              Stabbypossum_Log.Field ("action", "fsck")
              & Stabbypossum_Log.Field ("basedir", To_String (Config.Basedir))
              & Stabbypossum_Log.Field ("retry", "false"));

         Count := Count + 1;
         return;
      elsif Type_Name = "instance_policy_probe" then
         declare
            Remote_Host : constant String := String_Field (Message, "host");
         begin
            if not Stabbypossum_Instance_Policy_Helpers.Valid_Probe_Host
              (Remote_Host)
            then
               Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
            elsif not Stabbypossum_Instance_Policy_Probe.Process
              (Config, Remote_Host)
            then
               Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
            end if;

            Stabbypossum_Log.Debug_XULF
              (Context => "queue.instance-policy",
               Event   => "probe-job-processed",
               Reason  =>
                 (if Outcome = Stabbypossum_Spool_Helpers.Job_Succeeded
                  then "probe-complete"
                  elsif Outcome = Stabbypossum_Spool_Helpers.Invalid_Job
                  then "invalid-probe-job"
                  else "probe-retry-required"),
               File    => "src/activitypub/stabbypossum_queue_worker.adb",
               Line    => 1,
               Site    => "xulf-c8a909ea-635e-4417-84b2-e4f51a5bc4d1",
               Extra   =>
                 Stabbypossum_Log.Field
                   ("action", "process-instance-policy-probe")
                 & Stabbypossum_Log.Field ("remote-host", Remote_Host)
                 & Stabbypossum_Log.Field
                   ("outcome",
                    Stabbypossum_Spool_Helpers.Job_Result'Image (Outcome))
                 & Stabbypossum_Log.Field
                   ("retry",
                    (if Outcome = Stabbypossum_Spool_Helpers.Transient_Error
                     then "true" else "false")),
               Required_Fields =>
                 "action,remote-host,outcome,retry");
            Count := Count + 1;
            return;
         end;
      elsif Type_Name = "email" then
         declare
            Delivery : constant Stabbypossum_Email_Delivery.Delivery_Result :=
              Stabbypossum_Email_Delivery.Send (Config, Message);
         begin
            case Delivery is
               when Stabbypossum_Email_Delivery.Sent =>
                  declare
                     Message_Text : constant String :=
                       Stabbypossum_JSON.Write (Message);
                  begin
                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.email",
                        Event   => "sent",
                        Reason  => "smtp-accepted",
                        File    => "src/activitypub/stabbypossum_queue_worker.adb",
                        Line    => 1,
                        Site    => "xulf-62b3c673-1795-4cb3-a85c-1c756845d8b7",
                        Extra   =>
                          Stabbypossum_Log.Field ("retries", Integer (Retries))
                          & Stabbypossum_Log.Field
                            ("message-bytes", Integer (Message_Text'Length))
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields => "retries,message-bytes,retry");
                  end;
               when Stabbypossum_Email_Delivery.Skipped =>
                  Stabbypossum_Log.Debug_XULF
                    (Context => "queue.email",
                     Event   => "skipped",
                     Reason  => "email-delivery-disabled",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-10aa55f4-98d4-447d-8092-664281483810",
                     Extra   =>
                       Stabbypossum_Log.Field ("retries", Integer (Retries))
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields => "retries,retry");
               when Stabbypossum_Email_Delivery.Failed =>
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
            end case;
         end;

         Count := Count + 1;
         return;
      elsif Type_Name = "ntfy" then
         declare
            Ntfy_Message : constant String :=
              String_Field (Item, "message");
            Result : Stabbypossum_S2S_HTTP.HTTP_Result;
            Ntfy_User : Stabbypossum_Storage.User;
         begin
            if Principal_UID = ""
              or else not Stabbypossum_Storage.Open_User
                (Config, Principal_UID, Ntfy_User)
            then
               Outcome := Stabbypossum_Spool_Helpers.Permanent_Error;
            else
               declare
                  Ntfy_Server : constant String :=
                    String_Field (User_Config (Ntfy_User), "ntfy_server");
                  Ntfy_Token : constant String :=
                    String_Field (User_Config (Ntfy_User), "ntfy_token");
               begin
               if Ntfy_Server /= "" then
               Result := Stabbypossum_S2S_HTTP.Plain_Post_Text
                 (Ntfy_Server, Ntfy_Message, Ntfy_Token);

               if Result.Status < 200 or else Result.Status > 299 then
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
               end if;

               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.ntfy",
                  Event   => "post-result",
                  Reason  => "ntfy-post-complete",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 8266,
                  Site    => "xulf-f6b407ae-51ef-5317-a5bd-19bcaddb4efd",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "notify-ntfy")
                    & Stabbypossum_Log.Field ("server", Ntfy_Server)
                    & Stabbypossum_Log.Field ("status", Result.Status)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,server,status,retry");
               end if;
               end;
            end if;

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
            --  Sent only because the inbox is in the list of shared
            --  inboxes, to no one addressed: if it goes, it goes; if it
            --  is refused, or does not get there, amen.  No retry, no
            --  quarantine, and nothing held against the instance.
            Broadcast : constant Boolean := Boolean_Field (Item, "broadcast");
            Status : Integer := 0;
            Delivery_Result :
              Stabbypossum_Queue_Worker_Helpers.Output_Delivery_Result;
            Delivery : Stabbypossum_S2S_HTTP.HTTP_Result;
            Out_User : Stabbypossum_Storage.User;
            Effective_Retry_Max : constant Natural :=
              Stabbypossum_Queue_Worker_Helpers.Effective_Output_Retry_Max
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
              or else Stabbypossum_JSON.Kind (Message) = Stabbypossum_JSON.Null_Value
            then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.output",
                  Event   => "discard",
                  Reason  => "missing-queue-fields",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 7241,
                  Site    => "xulf-04bdadbd-a390-4e0b-876b-ffe800b7512e",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "discard-output")
                    & Stabbypossum_Log.Field ("uid",
                      (if Has_User then To_String (User.UID) else "unknown"))
                    & Stabbypossum_Log.Field ("actor", Key_ID)
                    & Stabbypossum_Log.Field ("activity-type",
                      String_Field (Message, "type", "unknown"))
                    & Stabbypossum_Log.Field ("activity-id",
                      String_Field (Message, "id", "unknown"))
                    & Stabbypossum_Log.Field ("inbox",
                      (if Inbox = "" then "missing" else Inbox))
                    & Stabbypossum_Log.Field ("keyid-present",
                      (if Key_ID = "" then "false" else "true"))
                    & Stabbypossum_Log.Field ("principal-present",
                      (if Principal_UID = "" then "false" else "true"))
                    & Stabbypossum_Log.Field ("message-present",
                      (if Stabbypossum_JSON.Kind (Message)
                        = Stabbypossum_JSON.Null_Value then "false" else "true"))
                    & Stabbypossum_Log.Field ("status", 0)
                    & Stabbypossum_Log.Field ("previous-status", P_Status)
                    & Stabbypossum_Log.Field ("retry-count", Retries)
                    & Stabbypossum_Log.Field
                      ("max-retry-count", Effective_Retry_Max)
                    & Stabbypossum_Log.Field ("next-retry-count", Retries)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,actor,activity-type,activity-id,inbox,"
                    & "keyid-present,principal-present,message-present,status,"
                    & "previous-status,retry-count,max-retry-count,"
                    & "next-retry-count,retry");
               Count := Count + 1;
               return;
            end if;

            if Opaque_Output_Action (Inbox) =
              Stabbypossum_Instance_Policy_Helpers.Discard_Before_Delivery
            then
               declare
                  Object : constant Stabbypossum_JSON.Value :=
                    Object_Field (Message, "object");
                  Signal : constant
                    Stabbypossum_Instance_Policy_Helpers.Opaque_Signal_Kind :=
                      Stabbypossum_Instance_Policy_Helpers
                        .Classify_Opaque_Signal
                          (Activity_Type => String_Field (Message, "type"),
                           Object_Type => Object_Type (Object),
                           Is_Poll_Vote => Queued_Message_Is_Poll_Vote,
                           Is_Validated_Group_Transport => False);
               begin
                  Stabbypossum_Log.Debug_XULF
                    (Context => "instance_policy.opaque",
                     Event   => "activity-quarantined",
                     Reason  => "opaque-instance-policy",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-d760c703-acde-4f1c-a633-6a68c9e11ca6",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("action", "discard-before-delivery")
                       & Stabbypossum_Log.Field ("direction", "outbound-s2s")
                       & Stabbypossum_Log.Field
                         ("uid",
                          (if Has_User then To_String (User.UID)
                           else Principal_UID))
                       & Stabbypossum_Log.Field ("inbox", Inbox)
                       & Stabbypossum_Log.Field
                         ("activity-type", String_Field (Message, "type"))
                       & Stabbypossum_Log.Field
                         ("activity-id", String_Field (Message, "id"))
                       & Stabbypossum_Log.Field
                         ("object-type", Object_Type (Object))
                       & Stabbypossum_Log.Field
                         ("signal",
                          Stabbypossum_Instance_Policy_Helpers
                            .Opaque_Signal_Kind'Image (Signal))
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,direction,uid,inbox,activity-type,activity-id,"
                       & "object-type,signal,retry");
               end;
               Count := Count + 1;
               return;
            end if;

            if Stabbypossum_Storage.Is_Instance_Blocked (Config, Inbox) then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.output",
                  Event   => "discard",
                  Reason  => "blocked-instance",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 7281,
                  Site    => "xulf-2f6a0299-fa50-49bf-b580-0b7c048b5b64",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "discard-output")
                    & Stabbypossum_Log.Field ("uid",
                      (if Has_User then To_String (User.UID) else "unknown"))
                    & Stabbypossum_Log.Field ("actor", Key_ID)
                    & Stabbypossum_Log.Field ("activity-type",
                      String_Field (Message, "type"))
                    & Stabbypossum_Log.Field ("activity-id",
                      String_Field (Message, "id"))
                    & Stabbypossum_Log.Field ("inbox", Inbox)
                    & Stabbypossum_Log.Field ("status", 0)
                    & Stabbypossum_Log.Field ("previous-status", P_Status)
                    & Stabbypossum_Log.Field ("retry-count", Retries)
                    & Stabbypossum_Log.Field
                      ("max-retry-count", Effective_Retry_Max)
                    & Stabbypossum_Log.Field ("next-retry-count", Retries)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,actor,activity-type,activity-id,inbox,status,"
                    & "previous-status,retry-count,max-retry-count,"
                    & "next-retry-count,retry");
               Count := Count + 1;
               return;
            end if;

            --  An instance that has not answered for days is not asked
            --  again: the job is closed, not deferred, and a line a day
            --  says so.
            if Stabbypossum_Dead_Instances.Is_Dead (Inbox) then
               if Stabbypossum_Dead_Instances.Should_Log_Drop (Inbox) then
                  Stabbypossum_Log.Warn_XULF
                    (Context => "queue.output",
                     Event   => "dropped",
                     Reason  => "dead-instance",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-3f6b0d82-9c14-4e7a-a2d5-8b1e7c4f0a96",
                     Extra   =>
                       Stabbypossum_Log.Field ("inbox", Inbox)
                       & Stabbypossum_Log.Field
                         ("host", Stabbypossum_Dead_Instances.Host_Of (Inbox))
                       & Stabbypossum_Log.Field
                         ("activity-type", String_Field (Message, "type"))
                       & Stabbypossum_Log.Field ("once-per", "day")
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "inbox,host,activity-type,once-per,retry");
               end if;
               Count := Count + 1;
               return;
            end if;

            if not Stabbypossum_Storage.Open_User
              (Config, Principal_UID, Out_User)
              or else To_String (Out_User.Actor) /= Key_ID
            then
               Outcome := Stabbypossum_Spool_Helpers.Permanent_Error;
               Count := Count + 1;
               return;
            end if;

            --  Not one word to an account this user has blocked.  The
            --  follower list no longer holds them, so a fanout does not
            --  reach here, but a reply or a mention addresses them
            --  directly and would -- and delivery has only ever asked
            --  about the instance, never about the account.
            if Target_Actor /= ""
              and then Stabbypossum_Storage.Is_Blocked (Out_User, Target_Actor)
            then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.output",
                  Event   => "discard",
                  Reason  => "blocked-account",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-7c5e1b93-4a26-4d08-8f71-2b6e0d94a35c",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "discard-output")
                    & Stabbypossum_Log.Field ("uid", To_String (Out_User.UID))
                    & Stabbypossum_Log.Field ("target-actor", Target_Actor)
                    & Stabbypossum_Log.Field ("inbox", Inbox)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,target-actor,inbox,retry");
               Count := Count + 1;
               return;
            end if;

            declare
               Delivery_Message : constant Stabbypossum_JSON.Value := Message;
            begin
               Delivery := Stabbypossum_S2S_HTTP.Signed_Request
                 (Config,
                  Out_User,
                  "POST",
                  Inbox,
                  Stabbypossum_JSON.Write (Delivery_Message),
                  Timeout);
            end;
            Status := Delivery.Status;
            Delivery_Result :=
              Stabbypossum_Queue_Worker_Helpers.Classify_Output_Delivery
                (Status, No_Retry);
            Stabbypossum_JSON.Set_Field (Item, "p_status", Integer'(if Status = 499 then 0 else Status));

            case Delivery_Result is
               when Stabbypossum_Queue_Worker_Helpers.Output_Delivered =>
                  null;
               when Stabbypossum_Queue_Worker_Helpers.Output_Retryable_Failure =>
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
               when Stabbypossum_Queue_Worker_Helpers.Output_Permanent_Failure =>
                  Outcome := Stabbypossum_Spool_Helpers.Permanent_Error;
            end case;
            if Broadcast then
               Outcome := Stabbypossum_Spool_Helpers.Job_Succeeded;
            end if;

            --  One line per remote delivery at the operator's log level:
            --  INFO when the inbox accepted the activity, ERR otherwise.
            declare
               Delivery_Reason : constant String :=
                 (case Delivery_Result is
                    when Stabbypossum_Queue_Worker_Helpers.Output_Delivered =>
                      "http-success",
                    when
                      Stabbypossum_Queue_Worker_Helpers.Output_Retryable_Failure =>
                      "retryable-http-status",
                    when
                      Stabbypossum_Queue_Worker_Helpers.Output_Permanent_Failure =>
                      (if Status = 421
                       then "misdirected-inbox-terminal"
                       else "permanent-http-status"));
               Delivery_Extra : constant String :=
                 Stabbypossum_Log.Field ("action", "signed-post")
                 & Stabbypossum_Log.Field ("uid", To_String (Out_User.UID))
                 & Stabbypossum_Log.Field ("actor", String_Field (Message, "actor"))
                 & Stabbypossum_Log.Field ("keyid", Key_ID)
                 & Stabbypossum_Log.Field ("activity-type",
                   String_Field (Message, "type"))
                 & Stabbypossum_Log.Field ("activity-id",
                   String_Field (Message, "id"))
                 & Stabbypossum_Log.Field
                   ("object-id", Object_ID (Object_Field (Message, "object")))
                 & Stabbypossum_Log.Field
                   ("object-type", Object_Type (Object_Field (Message, "object")))
                 & Stabbypossum_Log.Field ("inbox", Inbox)
                 & Stabbypossum_Log.Field ("status", Status)
                 & Stabbypossum_Log.Field ("previous-status", P_Status)
                 & Stabbypossum_Log.Field ("retry-count", Retries)
                 & Stabbypossum_Log.Field
                   ("max-retry-count", Effective_Retry_Max)
                 & Stabbypossum_Log.Field ("timeout-seconds", Integer (Timeout))
                 & Stabbypossum_Log.Field
                   ("content-type", To_String (Delivery.Content_Type))
                 & Stabbypossum_Log.Field
                   ("response-bytes", To_String (Delivery.Payload)'Length)
                 --  What a refusing inbox says is the only account of why:
                 --  Lemmy answers a 400 with {"error":"..."} and nothing
                 --  else.  The start of it, on failures only.
                 & Stabbypossum_Log.Field
                   ("response-excerpt",
                    (if Delivery_Result in
                          Stabbypossum_Queue_Worker_Helpers.Output_Delivered
                     then ""
                     else Response_Excerpt (To_String (Delivery.Payload))))
                 & Stabbypossum_Log.Field ("broadcast", Boolean'Image (Broadcast))
                 & Stabbypossum_Log.Field
                   ("retry",
                    (if Broadcast then "false"
                     else
                       (case Delivery_Result is
                          when
                            Stabbypossum_Queue_Worker_Helpers
                              .Output_Retryable_Failure => "true",
                          when others => "false")));
               Delivery_Required : constant String :=
                 "action,uid,actor,keyid,activity-type,activity-id,object-id,"
                 & "object-type,inbox,status,previous-status,retry-count,"
                 & "max-retry-count,timeout-seconds,content-type,"
                 & "response-bytes,retry";
            begin
               if Delivery_Result in
                 Stabbypossum_Queue_Worker_Helpers.Output_Delivered
               then
                  Stabbypossum_Log.Info_XULF
                    (Context => "queue.output",
                     Event   => "delivered",
                     Reason  => Delivery_Reason,
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 7419,
                     Site    => "xulf-7ed075fa-5efb-4f48-b925-86b7316b113b",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               elsif Broadcast then
                  Stabbypossum_Log.Info_XULF
                    (Context => "queue.output",
                     Event   => "broadcast-declined",
                     Reason  => Delivery_Reason,
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-5b9e2d47-1c83-4a6f-b0d4-8e7a3f2c6b19",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               elsif Delivery_Result in
                 Stabbypossum_Queue_Worker_Helpers.Output_Retryable_Failure
               then
                  Stabbypossum_Log.Warn_XULF
                    (Context => "queue.output",
                     Event   => "delivery-failed",
                     Reason  => Delivery_Reason,
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 7419,
                     Site    => "xulf-1e6c3a92-8b4d-4f57-9a0c-2d7e5b8f4c61",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               elsif Stabbypossum_Account_Block_Helpers
                       .Is_Account_Block_Rejection (Status)
               then
                  --  410 is the peer's statement that the account is gone:
                  --  it feeds the automatic block, it is not our error.
                  Stabbypossum_Log.Warn_XULF
                    (Context => "queue.output",
                     Event   => "delivery-failed",
                     Reason  => "remote-account-gone",
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-4d7b2e93-6a1c-4f58-9e0b-3c8d5a7f1e26",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               else
                  Stabbypossum_Log.Error_XULF
                    (Context => "queue.output",
                     Event   => "delivery-failed",
                     Reason  => Delivery_Reason,
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 7419,
                     Site    => "xulf-1e6c3a92-8b4d-4f57-9a0c-2d7e5b8f4c61",
                     Extra   => Delivery_Extra,
                     Required_Fields => Delivery_Required);
               end if;
            end;
            if Delivery_Result not in
                 Stabbypossum_Queue_Worker_Helpers.Output_Delivered
              and then not Broadcast
            then
               Stabbypossum_Stats.Count_Host
                 (Stabbypossum_Stats.Outbound_Failed,
                  Stabbypossum_URL_Helpers.Normalize_Host
                    (Stabbypossum_URL_Helpers.Hostname_From_URL (Inbox)));
            end if;

            declare
               Remote_Host : constant String :=
                 Stabbypossum_URL_Helpers.Normalize_Host
                   (Stabbypossum_URL_Helpers.Hostname_From_URL (Inbox));
               --  A machine that is not there has blocked nobody: a
               --  network failure is the dead-instance register's, and
               --  never moves the counter that leads to an opacity probe.
               Policy_Record : constant Integer :=
                 (if Status not in 200 .. 299
                    and then (Broadcast or else Stabbypossum_Remote_Failure.Noted)
                  then 0
                  else Stabbypossum_Storage.Instance_Policy_Delivery_Record
                    (Config,
                     Inbox,
                     Successful => Status in 200 .. 299));
               Enqueued : constant Boolean :=
                 Policy_Record = 1
                 and then Stabbypossum_Instance_Policy_Helpers.Valid_Probe_Host
                   (Remote_Host)
                 and then Stabbypossum_Queue_Publisher
                   .Publish_Instance_Policy_Probe
                     (To_String (Config.Basedir), Remote_Host);
            begin
               if Policy_Record /= 0 then
                  Stabbypossum_Log.Debug_XULF
                    (Context => "queue.instance-policy",
                     Event   => "probe-trigger-result",
                     Reason  =>
                       (if Policy_Record < 0 then "counter-storage-failed"
                        elsif Enqueued then "failure-threshold-reached"
                        else "probe-enqueue-failed"),
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 1,
                     Site    => "xulf-8ab91db3-87f4-4ca4-ad4e-83f392c963c4",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("action", "enqueue-instance-policy-probe")
                       & Stabbypossum_Log.Field ("inbox", Inbox)
                       & Stabbypossum_Log.Field ("remote-host", Remote_Host)
                       & Stabbypossum_Log.Field ("status", Status)
                       & Stabbypossum_Log.Field
                         ("counter-result", Policy_Record)
                       & Stabbypossum_Log.Field
                         ("enqueued", Boolean'Image (Enqueued))
                       & Stabbypossum_Log.Field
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
                      Stabbypossum_Account_Block_Helpers
                        .Is_Account_Block_Rejection (Status)))
            then
               declare
                  Account_Event : constant
                    Stabbypossum_Account_Block_Helpers.Account_Block_Event :=
                      (if Status >= 200 and then Status <= 299
                       then Stabbypossum_Account_Block_Helpers.Delivery_Accepted
                       else
                         Stabbypossum_Account_Block_Helpers
                           .Delivery_Block_Rejected);
                  Account_Result : constant Integer :=
                    Stabbypossum_Storage.Account_Block_Record
                      (Config, Out_User, Target_Actor, Account_Event);
               begin
                  Stabbypossum_Log.Debug_XULF
                    (Context => "queue.output",
                     Event   => "account-block-signal",
                     Reason  =>
                       (if Status >= 200 and then Status <= 299
                        then "target-account-accepted-delivery"
                        else "target-account-returned-block-status"),
                     File    => "src/activitypub/stabbypossum_queue_worker.adb",
                     Line    => 7535,
                     Site    => "xulf-b1fead11-0a69-4e58-9727-c9b3b2b94acd",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "record-account-signal")
                       & Stabbypossum_Log.Field
                         ("uid", To_String (Out_User.UID))
                       & Stabbypossum_Log.Field
                         ("actor", String_Field (Message, "actor"))
                       & Stabbypossum_Log.Field ("target-actor", Target_Actor)
                       & Stabbypossum_Log.Field ("inbox", Inbox)
                       & Stabbypossum_Log.Field ("status", Status)
                       & Stabbypossum_Log.Field ("previous-status", P_Status)
                       & Stabbypossum_Log.Field ("retry-count", Retries)
                       & Stabbypossum_Log.Field ("result", Account_Result)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,uid,actor,target-actor,inbox,status,"
                       & "previous-status,retry-count,result,retry");
               end;
            end if;

            Count := Count + 1;
            return;
         end;
      elsif Type_Name /= "input" then
         Outcome := Stabbypossum_Spool_Helpers.Invalid_Job;
         Stabbypossum_Log.Debug_XULF
           (Context => "queue.item",
            Event   => "skipped",
            Reason  => "unexpected-envelope-type",
            File    => "src/activitypub/stabbypossum_queue_worker.adb",
            Line    => 7611,
            Site    => "xulf-b02ea78b-1709-4241-91b3-f8f78bad60fe",
            Extra   =>
              Stabbypossum_Log.Field ("envelope-type", Type_Name)
              & Stabbypossum_Log.Field ("retries", Integer (Retries))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "envelope-type,retries,retry");
         Count := Count + 1;
         return;
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "queue.input",
         Event   => "processing",
         Reason  => "queue-message-dispatch",
         File    => "src/activitypub/stabbypossum_queue_worker.adb",
         Line    => 7626,
         Site    => "xulf-9ac19097-fc6c-4050-81d0-16aaa501ee10",
         Extra   =>
           Stabbypossum_Log.Field
             ("scope",
              (if Has_User then "user:" & To_String (User.UID) else "shared"))
           & Stabbypossum_Log.Field
             ("uid", (if Has_User then To_String (User.UID) else "n/a"))
           & Stabbypossum_Log.Field
             ("type", String_Field (Message, "type", "(missing)"))
           & Stabbypossum_Log.Field
             ("actor", String_Field (Message, "actor", "(missing)"))
           & Stabbypossum_Log.Field
             ("activity-id", String_Field (Message, "id", "(missing)"))
           & Stabbypossum_Log.Field ("retries", Integer (Retries)),
         Required_Fields => "scope,uid,type,actor,activity-id,retries");

      Result := Process_Input_Message
        (Config, Has_User, User, Request, Message, Verified_Key_ID,
         Parent_Job_ID, Parent_Order_Key);

      Stabbypossum_Log.Debug_XULF
        (Context => "queue.input",
         Event   => "result",
         Reason  => "queue-message-processed",
         File    => "src/activitypub/stabbypossum_queue_worker.adb",
         Line    => 7650,
         Site    => "xulf-b13ebff7-3a98-4923-925a-6bb81eab8875",
         Extra   =>
           Stabbypossum_Log.Field ("result", Result_Label (Result))
           & Stabbypossum_Log.Field ("action", Result_Action (Result))
           & Stabbypossum_Log.Field ("retry", Result_Retry (Result))
           & Stabbypossum_Log.Field
             ("scope",
              (if Has_User then "user:" & To_String (User.UID) else "shared"))
           & Stabbypossum_Log.Field
             ("uid", (if Has_User then To_String (User.UID) else "n/a"))
           & Stabbypossum_Log.Field
             ("type", String_Field (Message, "type", "(missing)"))
           & Stabbypossum_Log.Field
             ("actor", String_Field (Message, "actor", "(missing)"))
           & Stabbypossum_Log.Field
             ("activity-id", String_Field (Message, "id", "(missing)"))
           & Stabbypossum_Log.Field ("retries", Integer (Retries)),
         Required_Fields =>
           "result,action,retry,scope,uid,type,actor,activity-id,retries");

      if Result = Transient_Error then
         Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
      elsif Result = Fatal_Error then
         Outcome := Stabbypossum_Spool_Helpers.Permanent_Error;
      elsif Result = Propagate_To_Users then
         declare
            Activity : constant
              Stabbypossum_Inbound_Disposition_Helpers.Activity_Class :=
                Stabbypossum_Inbound_Disposition_Helpers.Classify_Activity
                  (String_Field (Message, "type"));
            Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
            Actor : constant String := String_Field (Message, "actor");
            Request_Host : constant String :=
              Stabbypossum_URL_Helpers.Normalize_Host
                (String_Field (Request, "host"));
            Canonical_Host : constant String :=
              Stabbypossum_URL_Helpers.Normalize_Host
                (To_String (Config.Host));
            Alias_Request : constant Boolean :=
              Request_Host /= ""
              and then Request_Host /= Canonical_Host
              and then Stabbypossum_Webfinger_Aliases.Host_Is_Configured_Alias
                (Config, Request_Host);
            Audience : constant
              Stabbypossum_Inbound_Disposition_Helpers.Audience_Class :=
                Inbound_Audience (Message, Object, Actor);
            --  The validation stage already checked the sender and recorded
            --  its verdict (and its side effects: readmission proof, probe)
            --  in data.validation. Jobs that skipped it (trusted publish
            --  path, jobs spooled before the stage existed) are checked here.
            Verdict : constant Stabbypossum_JSON.Value :=
              Optional_Object_Field (Item, "validation");
            Validated : constant Boolean :=
              Stabbypossum_JSON.Kind (Verdict) = Stabbypossum_JSON.Object_Value;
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
               else Stabbypossum_Storage.Is_Instance_Manually_Blocked
                 (Config, Actor));
            Auto_Nuked : constant Boolean :=
              (if Validated then Boolean_Field (Verdict, "automatic_nuke")
               else Stabbypossum_Storage.Is_Instance_Automatically_Blocked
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
              Stabbypossum_Inbound_Disposition_Helpers.Disposition_Plan :=
                Stabbypossum_Inbound_Disposition_Helpers.Decide
                  ((Stage => Stabbypossum_Inbound_Disposition_Helpers
                               .Global_S2S_Routing,
                    Authority =>
                      (if Alias_Request
                       then Stabbypossum_Inbound_Disposition_Helpers.Alias_Authority
                       else Stabbypossum_Inbound_Disposition_Helpers
                         .Canonical_Authority),
                    Activity => Activity,
                    Structurally_Valid =>
                      Stabbypossum_JSON.Kind (Message) = Stabbypossum_JSON.Object_Value and then Actor /= "",
                    Already_Processed => False,
                    Audience => Audience,
                    Targets_Local_Alias =>
                      Stabbypossum_Webfinger_Aliases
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
            Search : Stabbypossum_FS.Search_Type;
            Ent    : Ada.Directories.Directory_Entry_Type;
            Search_Open : Boolean := False;
            Propagated_Count : Natural := 0;
            Federated_Result : Federated_Store_Result := Federated_Rejected;
            Archived_No_Destination : Boolean := False;
         begin
            if Auto_Nuked then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.disposition",
                  Event   => "rejected",
                  Reason  => "automatic-instance-nuke",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 1,
                  Site    => "xulf-5c8e2a17-4d9b-4f36-a1e0-7b3f6d2c9a58",
                  Extra   =>
                    Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field
                      ("activity-type", String_Field (Message, "type"))
                    & Stabbypossum_Log.Field
                      ("activity-id", String_Field (Message, "id"))
                    & Stabbypossum_Log.Field
                      ("signed", (if Verified_Key_ID /= "" then "true" else "false"))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "actor,activity-type,activity-id,signed,retry");
            end if;
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.disposition",
               Event   => "selected",
               Reason  =>
                 Stabbypossum_Inbound_Disposition_Helpers.Decision_Reason'Image
                   (Plan.Reason),
               File    => "src/activitypub/stabbypossum_queue_worker.adb",
               Line    => 1,
               Site    => "xulf-cf097fd6-acde-48c0-a03f-5345c391c3b5",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "route-global-input")
                 & Stabbypossum_Log.Field ("activity-id", String_Field (Message, "id"))
                 & Stabbypossum_Log.Field ("activity-type", String_Field (Message, "type"))
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("request-host", Request_Host)
                 & Stabbypossum_Log.Field ("alias-authority", Boolean'Image (Alias_Request))
                 & Stabbypossum_Log.Field
                   ("audience",
                    Stabbypossum_Inbound_Disposition_Helpers.Audience_Class'Image
                      (Audience))
                 & Stabbypossum_Log.Field ("fan-out", Boolean'Image (Plan.Fan_Out))
                 & Stabbypossum_Log.Field ("federated", Boolean'Image (Plan.Federated))
                 & Stabbypossum_Log.Field
                   ("outcome",
                    Stabbypossum_Inbound_Disposition_Helpers.Terminal_Outcome'Image
                      (Plan.Outcome))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,activity-id,activity-type,actor,request-host,"
                 & "alias-authority,audience,fan-out,federated,outcome,retry");

            if Plan.Federated
              or else
                (Activity = Stabbypossum_Inbound_Disposition_Helpers.Delete_Content
                 and then Plan.Protocol_State)
            then
               Federated_Result := Store_Public_Federated
                 (Publish_Delete_View => Plan.Federated);
               if Federated_Result = Federated_Retry then
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
               end if;
            end if;

            if Plan.Fan_Out and then Stabbypossum_FS.Exists (User_Root) then
               Stabbypossum_FS.Start_Search
                 (Search, User_Root, "", [Ada.Directories.Directory => True,
                                          others => False]);
               Search_Open := True;
               while Stabbypossum_FS.More_Entries (Search) loop
                  Stabbypossum_FS.Get_Next_Entry (Search, Ent);
                  declare
                     UID : constant String :=
                       Ada.Directories.Simple_Name (Ent);
                     Local_User : Stabbypossum_Storage.User;
                  begin
                     if UID /= "." and then UID /= ".."
                       and then Stabbypossum_Storage.Open_User
                         (Config, UID, Local_User)
                       and then Is_Message_For_User (Config, Local_User, Message)
                     then
                        Propagated_Count := Propagated_Count + 1;
                        if not Stabbypossum_Queue_Publisher.Publish_Input_Child
                          (To_String (Config.Basedir),
                           UID,
                           Parent_Job_ID,
                           Message,
                           Request,
                           Verified_Key_ID)
                        then
                           Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
                           Stabbypossum_Log.Error_XULF
                             (Context => "queue.input",
                              Event   => "propagate-failed",
                              Reason  => "shared-user-enqueue-failed",
                              File    =>
                                "src/activitypub/stabbypossum_queue_worker.adb",
                              Line    => 8345,
                              Extra   =>
                                Stabbypossum_Log.Field
                                  ("action", "propagate-shared-input")
                                & Stabbypossum_Log.Field ("uid", UID)
                                & Stabbypossum_Log.Field
                                  ("type",
                                   String_Field
                                     (Message, "type", "(missing)"))
                                & Stabbypossum_Log.Field
                                  ("actor",
                                   String_Field
                                     (Message, "actor", "(missing)"))
                                & Stabbypossum_Log.Field
                                  ("activity-id",
                                   String_Field (Message, "id", "(missing)"))
                                & Stabbypossum_Log.Field ("retry", "true"));
                        end if;
                     end if;
                  end;
               end loop;
               Stabbypossum_FS.End_Search (Search);
               Search_Open := False;
            end if;

            if Outcome /= Stabbypossum_Spool_Helpers.Transient_Error
              and then Propagated_Count = 0
              and then Federated_Result /= Federated_Applied
            then
               Archived_No_Destination :=
                 Stabbypossum_Storage.Archive_Ignored (Config, Message);
               if not Archived_No_Destination then
                  Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
               end if;
            end if;

            Stabbypossum_Log.Debug_XULF
              (Context => "queue.disposition",
               Event   => "completed",
               Reason  =>
                 (if Outcome = Stabbypossum_Spool_Helpers.Transient_Error
                  then "effect-incomplete"
                  elsif Plan.Outcome = Stabbypossum_Inbound_Disposition_Helpers.Rejected
                  then "explicit-rejection"
                  elsif Plan.Outcome = Stabbypossum_Inbound_Disposition_Helpers.Duplicate
                  then "explicit-duplicate"
                  elsif Plan.Federated
                    and then Federated_Result = Federated_Rejected
                  then "federated-object-rejected"
                  elsif Archived_No_Destination
                  then "archived-no-destination"
                  else "effects-applied"),
               File    => "src/activitypub/stabbypossum_queue_worker.adb",
               Line    => 1,
               Site    => "xulf-d25dfb38-c885-4de9-a5fc-d4e1dc1e2014",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "complete-global-routing")
                 & Stabbypossum_Log.Field ("activity-id", String_Field (Message, "id"))
                 & Stabbypossum_Log.Field ("activity-type", String_Field (Message, "type"))
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("propagated-count", Propagated_Count)
                 & Stabbypossum_Log.Field
                   ("federated-result", Federated_Store_Result'Image (Federated_Result))
                 & Stabbypossum_Log.Field
                   ("archived-no-destination",
                    Boolean'Image (Archived_No_Destination))
                 & Stabbypossum_Log.Field
                   ("retry",
                    Boolean'Image
                      (Outcome = Stabbypossum_Spool_Helpers.Transient_Error)),
               Required_Fields =>
                 "action,activity-id,activity-type,actor,propagated-count,"
                 & "federated-result,archived-no-destination,retry");
         exception
            when Error : others =>
               if Search_Open then
                  Stabbypossum_FS.End_Search (Search);
               end if;
               Stabbypossum_Log.Error_XULF
                 (Context => "queue.input",
                  Event   => "propagate-failed",
                  Reason  => "shared-user-scan-exception",
                  File    => "src/activitypub/stabbypossum_queue_worker.adb",
                  Line    => 8374,
                  Extra   =>
                    Stabbypossum_Log.Field
                      ("action", "propagate-shared-input")
                    & Stabbypossum_Log.Field ("user-root", User_Root)
                    & Stabbypossum_Log.Field
                      ("type", String_Field (Message, "type", "(missing)"))
                    & Stabbypossum_Log.Field
                      ("actor", String_Field (Message, "actor", "(missing)"))
                    & Stabbypossum_Log.Field
                      ("activity-id",
                       String_Field (Message, "id", "(missing)"))
                    & Stabbypossum_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Stabbypossum_Log.Field ("retry", "true"));
               raise;
         end;
      end if;

      Count := Count + 1;
   exception
      when Error : others =>
         Outcome := Stabbypossum_Spool_Helpers.Transient_Error;
         Stabbypossum_Log.Error_XULF
           (Context => "queue.worker",
            Event   => "effect-failed",
            Reason  => "job-effect-exception",
            File    => "src/activitypub/stabbypossum_queue_worker.adb",
            Line    => 9880,
            Extra   =>
              Stabbypossum_Log.Field ("action", "execute-job")
              & Stabbypossum_Log.Field ("job-id", Parent_Job_ID)
              & Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "true"));
   end Process_Queue_Item;
