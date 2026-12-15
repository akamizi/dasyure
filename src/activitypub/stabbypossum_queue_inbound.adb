with Stabbypossum_Block_Rules;
with Stabbypossum_JSON;
with Stabbypossum_Counter_Delivery;
with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_Notification_Ref_Helpers;
separate (Stabbypossum_Queue)
   function Process_Input_Message
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Has_User : Boolean;
      User    : Stabbypossum_Storage.User;
      Request : Stabbypossum_JSON.Value;
      Message : Stabbypossum_JSON.Value;
      Verified_Key_ID : String := "";
      Parent_Job_ID : String;
      Parent_Order_Key : String) return Input_Result
   is
      use Stabbypossum_JSON;

      Actor     : constant String := String_Field (Message, "actor");
      Type_Name : constant String := String_Field (Message, "type", "Note");
      Activity_ID : constant String := String_Field (Message, "id", "unknown");
      Object    : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
      Utype      : constant String := Object_Type (Object);
      Key_ID     : Stabbypossum_Storage.Text :=
        To_Unbounded_String
          ((if Verified_Key_ID /= "" then Verified_Key_ID else Actor));
      Actor_Object : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Do_Notify  : Boolean := False;
      Notify_Type : Unbounded_String := To_Unbounded_String (Type_Name);
      Notify_Utype : Unbounded_String := To_Unbounded_String (Utype);
      Notify_Objid : Unbounded_String := Null_Unbounded_String;
      --  Who the notification is from: the sender, except for a comment a
      --  community relays, which is from the person who wrote it.
      Notify_Actor : Unbounded_String := Null_Unbounded_String;
      Has_HTTP_Proof_Context : constant Boolean :=
        String_Field (Request, "method") /= ""
        or else String_Field (Request, "signature") /= "";
      Signature_Verified : Boolean := Verified_Key_ID /= "";

      procedure Mark_Notify
        (Event_Type : String := Type_Name;
         Event_Utype : String := Utype;
         Objid : String := "";
         Event_Actor : String := Actor)
      is
      begin
         --  Nothing a blocked or muted actor does is worth a notification,
         --  even the protocol effects (Block, Flag) that are still recorded.
         Do_Notify := Event_Actor /= To_String (User.Actor)
           and then not Stabbypossum_Storage.Is_Silenced (User, Event_Actor);
         Notify_Actor := To_Unbounded_String (Event_Actor);
         Notify_Type := To_Unbounded_String (Event_Type);
         Notify_Utype := To_Unbounded_String (Event_Utype);
         Notify_Objid := To_Unbounded_String (Objid);
      end Mark_Notify;

      --  The job is put back to be tried again: which step did not finish,
      --  so a job that runs out of tries says where it stopped.  Point
      --  names the place in this file.
      procedure Deferred (Step, Point : String) is
      begin
         Stabbypossum_Log.Warn_XULF
           (Context => "queue.input",
            Event   => "deferred",
            Reason  => Step,
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 1,
            Site    => "xulf-6daa0506-7d73-4778-9c7e-40389ed1be72",
            Extra   =>
              Stabbypossum_Log.Field ("point", Point)
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "point,uid,actor,type,activity-id,retry");
      end Deferred;

      --  Object_ID is the object the entry must be bound to; "" accepts the
      --  one the record holds and returns it in Bound_Object.
      function Resolve_Bound_Key
        (Target       : Stabbypossum_Local_Delivery.Delivery_Target;
         Identity     : String;
         Object_ID    : String;
         For_New      : Boolean;
         Key          : out Unbounded_String;
         Bound_Object : out Unbounded_String) return Boolean
      is
         Lookup : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
         Reservation : Stabbypossum_Local_Delivery.Entry_Key_Reservation_Status;
         Records : Natural := 0;
         Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;

         procedure Report (Failure : Boolean; Event, Reason, Detail : String) is
            Extra : constant String :=
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
              & Stabbypossum_Log.Field ("entry-id", Identity)
              & Stabbypossum_Log.Field
                ("for-new", (if For_New then "true" else "false"))
              & Stabbypossum_Log.Field ("status", Detail)
              & Stabbypossum_Log.Field
                ("retry", (if Failure then "true" else "false"));
            Required : constant String :=
              "uid,parent-job-id,entry-id,for-new,status,retry";
         begin
            if Failure then
               Stabbypossum_Log.Error_XULF
                 (Context => "local-delivery.inbound",
                  Event   => Event,
                  Reason  => Reason,
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 1,
                  Site    => "xulf-b3e17d9a-2c48-4f60-9d5b-7a1e8c4f2d93",
                  Extra   => Extra,
                  Required_Fields => Required);
            else
               Stabbypossum_Log.Info_XULF
                 (Context => "local-delivery.inbound",
                  Event   => Event,
                  Reason  => Reason,
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 1,
                  Site    => "xulf-6f2a0c85-9e3d-41b7-a4c6-d8b5e1f7a320",
                  Extra   => Extra,
                  Required_Fields => Required);
            end if;
         end Report;
      begin
         Key := Null_Unbounded_String;
         Bound_Object := Null_Unbounded_String;
         Stabbypossum_Local_Delivery.Find_Entry_Key
           (Target, Identity, Object_ID, Key, Bound_Object, Lookup);
         if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered
         then
            Stabbypossum_Local_Delivery.Recover_Journal
              (Target, Records, Recovery);
            Report
              (Recovery not in
                 Stabbypossum_Local_Delivery.Journal_Recovery_Ready
                 | Stabbypossum_Local_Delivery.Journal_Recovery_Empty,
               "journal-recovery",
               "entry-key-lookup-found-journal-not-recovered",
               Stabbypossum_Local_Delivery.Journal_Recovery_Status'Image
                 (Recovery));
            if Recovery not in
              Stabbypossum_Local_Delivery.Journal_Recovery_Ready
              | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
            then
               return False;
            end if;
            Stabbypossum_Local_Delivery.Find_Entry_Key
              (Target, Identity, Object_ID, Key, Bound_Object, Lookup);
         end if;
         if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Found then
            return True;
         elsif Lookup = Stabbypossum_Local_Delivery.Entry_Key_Not_Found then
            if For_New then
               Stabbypossum_Local_Delivery.Reserve_Entry_Key
                 (Target        => Target,
                  Entry_ID      => Identity,
                  Object_ID     => Identity,
                  Suggested_Key => Parent_Order_Key,
                  Entry_Key     => Key,
                  Status        => Reservation);
               if Reservation not in
                 Stabbypossum_Local_Delivery.Entry_Key_Reserved
                 | Stabbypossum_Local_Delivery.Entry_Key_Reservation_Reused
               then
                  Report
                    (True, "resolve-local-key-failed",
                     "entry-key-reservation-rejected",
                     Stabbypossum_Local_Delivery.Entry_Key_Reservation_Status'Image
                       (Reservation));
                  return False;
               end if;
            end if;
            return True;
         end if;
         Report
           (True, "resolve-local-key-failed", "entry-key-lookup-failed",
            Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status'Image (Lookup));
         return False;
      end Resolve_Bound_Key;

      function Resolve_Local_Key
        (Target  : Stabbypossum_Local_Delivery.Delivery_Target;
         Identity : String;
         For_New : Boolean;
         Key     : out Unbounded_String) return Boolean
      is
         Bound_Object : Unbounded_String;
      begin
         return Resolve_Bound_Key
           (Target, Identity, Identity, For_New, Key, Bound_Object);
      end Resolve_Local_Key;

      --  One counter delta for every timeline holding Object; the member is
      --  the acting remote actor's handle, or a reply id for reply counters.
      function Deliver_Counter
        (Object_ID : String;
         Kind      : Stabbypossum_Counter_Delivery.Counter_Delta_Kind;
         Member    : String) return Boolean
      is
      begin
         return Object_ID = ""
           or else Member = ""
           or else Stabbypossum_Counter_Delivery.Publish
             (Config, Parent_Job_ID, Parent_Order_Key, Object_ID, Kind, Member);
      end Deliver_Counter;

      function Publish_Upsert
        (Status_Object : Stabbypossum_JSON.Value;
         Timeline      : Stabbypossum_Local_Delivery.Timeline_Kind;
         Announcer     : String) return Boolean
      is
         ID : constant String := Object_ID (Status_Object);
         Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
           Stabbypossum_Local_Delivery.User_Target (User, Timeline);
         Entry_Key : Unbounded_String;
         Projection : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      begin
         if not Has_User or else ID = "" then
            return True;
         elsif not Resolve_Local_Key (Target, ID, True, Entry_Key) then
            return False;
         end if;
         Projection := Stabbypossum_Status_Projection.Timeline.For_Timeline
           (Config, User, Status_Object, Announcer);
         if Stabbypossum_JSON.Kind (Projection) /= Stabbypossum_JSON.Object_Value then
            return False;
         end if;
         return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
           (Base            => To_String (Config.Basedir),
            UID             => To_String (User.UID),
            Parent_Job_ID   => Parent_Job_ID,
            Timeline        => Timeline,
            Operation       => Stabbypossum_Local_Delivery.Upsert_Operation,
            Entry_Key       => To_String (Entry_Key),
            Mutation_Key    => Parent_Order_Key,
            Entry_ID        => ID,
            Object_ID       => ID,
            Revision        => Stabbypossum_Status_Projection.Revision (Projection),
            Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
            Projection      => Projection);
      end Publish_Upsert;

      --  A boost by someone the reader follows goes to Home as theirs: the
      --  booster's account, the boosted post inside it, under the id of
      --  the Announce.  Two people boosting one post are two entries, and
      --  the post itself is not shown as if its author were followed.
      function Publish_Reblog_Upsert
        (Announce      : Stabbypossum_JSON.Value;
         Status_Object : Stabbypossum_JSON.Value) return Boolean
      is
         ID : constant String := String_Field (Announce, "id");
         Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
           Stabbypossum_Local_Delivery.User_Target
             (User, Stabbypossum_Local_Delivery.Home_Timeline);
         Entry_Key : Unbounded_String;
         Projection : Stabbypossum_JSON.Value;
      begin
         if not Has_User or else ID = "" then
            return True;
         elsif not Resolve_Local_Key (Target, ID, True, Entry_Key) then
            return False;
         end if;
         Projection := Stabbypossum_Status_Projection.Build_Remote_Reblog
           (Config, Announce,
            Stabbypossum_Status_Projection.Timeline.For_Timeline
              (Config, User, Status_Object));
         if Stabbypossum_JSON.Kind (Projection) /= Stabbypossum_JSON.Object_Value then
            return False;
         end if;
         return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
           (Base            => To_String (Config.Basedir),
            UID             => To_String (User.UID),
            Parent_Job_ID   => Parent_Job_ID,
            Timeline        => Stabbypossum_Local_Delivery.Home_Timeline,
            Operation       => Stabbypossum_Local_Delivery.Upsert_Operation,
            Entry_Key       => To_String (Entry_Key),
            Mutation_Key    => Parent_Order_Key,
            Entry_ID        => ID,
            Object_ID       => ID,
            Revision        => Stabbypossum_Status_Projection.Revision (Projection),
            Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
            Projection      => Projection);
      end Publish_Reblog_Upsert;

      --  Where a status goes.  A community's message is not Home's: the
      --  post that opens a thread in a community this reader follows goes
      --  to the groups timeline, and a comment -- or anything from a
      --  community not followed -- to no timeline at all; it is stored,
      --  and the thread view finds it.  Everything else goes to Home.
      --
      --  A reply to the reader's own post in a community is the community's
      --  too, though its author's server seldom says so (Mastodon sends no
      --  audience): addressed to the reader, it is a notification.
      function Publish_Content_Upsert
        (Status_Object : Stabbypossum_JSON.Value;
         Announcer     : String := "") return Boolean
      is
         Port : constant Stabbypossum_Group_Port.Reader :=
           Stabbypossum_Group_Port.For_Reader (Config, User);

         function Community_Answered return String is
            Parent : Stabbypossum_JSON.Value;
         begin
            if Is_Message_Mine (User, In_Reply_To (Status_Object))
              and then Recipients_Contain (Config, Status_Object, User)
              and then Stabbypossum_Storage.Get_Object
                (Config, In_Reply_To (Status_Object), Parent)
            then
               return Stabbypossum_Groups.Federation.Community_Of
                 (Port, Parent);
            end if;
            return "";
         end Community_Answered;

         Declared : constant String :=
           Stabbypossum_Groups.Federation.Community_Of
             (Port, Status_Object, Announcer);
         Community : constant String :=
           (if Declared /= "" then Declared else Community_Answered);
      begin
         if Community = "" then
            return Publish_Upsert
              (Status_Object, Stabbypossum_Local_Delivery.Home_Timeline,
               Announcer);
         elsif Port.Is_Following (Community)
           and then In_Reply_To (Status_Object) = ""
         then
            return Publish_Upsert
              (Status_Object, Stabbypossum_Local_Delivery.Groups_Timeline,
               Announcer);
         end if;
         Stabbypossum_Log.Info_XULF
           (Context => "group.timeline",
            Event   => "no-timeline",
            Reason  =>
              (if Port.Is_Following (Community) then "comment-in-community"
               else "community-not-followed"),
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 1,
            Site    => "xulf-91e4c7a2-5b38-4d0f-a6e9-3c2f8b1d7e50",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("community", Community)
              & Stabbypossum_Log.Field ("object-id", Object_ID (Status_Object))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,community,object-id,retry");
         return True;
      end Publish_Content_Upsert;

      --  A community that banned this reader is left: nobody can speak in
      --  it any more, and following it would only keep its posts coming.
      --  Lemmy says so with a Block whose target is the community, sent
      --  by a moderator or announced by the community itself.  True when
      --  Banned is this reader and Community one it follows.
      function Leave_Banning_Community (Community, Banned : String)
        return Boolean is
      begin
         if Community = ""
           or else not Stabbypossum_Storage.Is_Following (User, Community)
           or else not (Banned = To_String (User.Actor)
                        or else Banned = To_String (User.Actor_Alt))
         then
            return False;
         end if;
         if Stabbypossum_Storage.Delete_Following (User, Community) then
            Stabbypossum_Log.Info_XULF
              (Context => "group.membership",
               Event   => "left",
               Reason  => "banned-from-community",
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 1,
               Site    => "xulf-4e8b2d17-a9c5-4f63-8d01-b7e2c6a9f354",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("community", Community)
                 & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,community,activity-id,retry");
         else
            Stabbypossum_Log.Error_XULF
              (Context => "group.membership",
               Event   => "leave-failed",
               Reason  => "following-not-deleted",
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 1,
               Site    => "xulf-c3a9e6f1-08d4-4b72-95e3-1f7d2b8a6c40",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("community", Community)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "uid,community,retry");
         end if;
         return True;
      end Leave_Banning_Community;

      function Publish_Timeline_Delete
        (Target_User : Stabbypossum_Storage.User;
         ID          : String;
         For_New     : Boolean;
         Timeline    : Stabbypossum_Local_Delivery.Timeline_Kind) return Boolean
      is
         Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
           Stabbypossum_Local_Delivery.User_Target (Target_User, Timeline);
         Entry_Key : Unbounded_String;
         Empty : constant Stabbypossum_JSON.Value := Create_Object;
      begin
         if not Has_User or else ID = "" then
            return True;
         elsif not Resolve_Local_Key (Target, ID, For_New, Entry_Key) then
            return False;
         elsif Entry_Key = Null_Unbounded_String then
            return True;
         end if;
         return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
           (Base            => To_String (Config.Basedir),
            UID             => To_String (Target_User.UID),
            Parent_Job_ID   => Parent_Job_ID,
            Timeline        => Timeline,
            Operation       => Stabbypossum_Local_Delivery.Delete_Operation,
            Entry_Key       => To_String (Entry_Key),
            Mutation_Key    => Parent_Order_Key,
            Entry_ID        => ID,
            Object_ID       => ID,
            Revision        => "",
            Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
            Projection      => Empty);
      end Publish_Timeline_Delete;

      --  A status a reader may hold is in Home or in the groups timeline;
      --  a delete reaches both.
      function Publish_Home_Delete
        (Target_User : Stabbypossum_Storage.User;
         ID          : String;
         For_New     : Boolean) return Boolean is
        (Publish_Timeline_Delete
           (Target_User, ID, For_New, Stabbypossum_Local_Delivery.Home_Timeline)
         and then Publish_Timeline_Delete
           (Target_User, ID, For_New, Stabbypossum_Local_Delivery.Groups_Timeline));

      function Publish_Other_Home_Deletes (ID : String) return Boolean is
         Root : constant String :=
           Ada.Directories.Compose (To_String (Config.Basedir), "user");
         Visit_OK : Boolean := True;

         procedure Visit (Path : String) is
            UID : constant String := Ada.Directories.Simple_Name (Path);
            Target_User : Stabbypossum_Storage.User;
         begin
            if UID = To_String (User.UID) then
               null;
            elsif not Stabbypossum_FS.Exists
              (Ada.Directories.Compose (Path, "user.json"))
            then
               --  No account here, only what a failed creation left: no
               --  home either, and nothing worth a warning per Delete.
               null;
            elsif not Stabbypossum_Storage.Open_User (Config, UID, Target_User)
            then
               --  A folder that is no account has no home to clean.  Taken
               --  as a failure, it held back every Delete for every reader.
               Stabbypossum_Log.Warn_XULF
                 (Context => "queue.input",
                  Event   => "user-skipped",
                  Reason  => "user-unreadable",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 1,
                  Site    => "xulf-994cc91d-5df5-4235-a880-25dcbde414ee",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", UID)
                    & Stabbypossum_Log.Field ("object-id", ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,object-id,retry");
            elsif not Publish_Home_Delete (Target_User, ID, For_New => False)
            then
               Visit_OK := False;
            end if;
         end Visit;
      begin
         return Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
           (Root, Visit'Access) and then Visit_OK;
      end Publish_Other_Home_Deletes;

      function Publish_Federated_Delete (ID : String) return Boolean is
         Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
           Stabbypossum_Local_Delivery.Federated_Target (Config);
         Entry_Key : Unbounded_String;
         Empty : constant Stabbypossum_JSON.Value := Create_Object;
      begin
         if ID = "" then
            return True;
         elsif not Resolve_Local_Key (Target, ID, True, Entry_Key) then
            return False;
         end if;
         return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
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
            Projection      => Empty);
      end Publish_Federated_Delete;

      --  A notification is keyed by the activity that caused it, so a
      --  Delete names it only through the reference left on the status it
      --  embeds (Add_Notification_Ref), and an Undo through the id of the
      --  activity it undoes.  A notification that is not there is nothing
      --  to delete.
      function Publish_Notification_Delete
        (Target_User : Stabbypossum_Storage.User;
         Identity    : String) return Boolean
      is
         Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
           Stabbypossum_Local_Delivery.User_Target
             (Target_User, Stabbypossum_Local_Delivery.Notifications_Timeline);
         Entry_Key : Unbounded_String;
         Bound_Object : Unbounded_String;
         Empty : constant Stabbypossum_JSON.Value := Create_Object;
      begin
         if Identity = "" then
            return True;
         elsif not Resolve_Bound_Key
           (Target, Identity, "", False, Entry_Key, Bound_Object)
         then
            return False;
         elsif Entry_Key = Null_Unbounded_String then
            return True;
         end if;
         return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
           (Base            => To_String (Config.Basedir),
            UID             => To_String (Target_User.UID),
            Parent_Job_ID   => Parent_Job_ID,
            Timeline        => Stabbypossum_Local_Delivery.Notifications_Timeline,
            Operation       => Stabbypossum_Local_Delivery.Delete_Operation,
            Entry_Key       => To_String (Entry_Key),
            Mutation_Key    => Parent_Order_Key,
            Entry_ID        => Identity,
            Object_ID       => To_String (Bound_Object),
            Revision        => "",
            Projection_Type => Stabbypossum_Local_Delivery.Notification_Projection,
            Projection      => Empty);
      end Publish_Notification_Delete;

      function Publish_Notification_Deletes (ID : String) return Boolean is
         Refs : constant Stabbypossum_JSON.Value :=
           Stabbypossum_Storage.Object_Notification_Refs (Config, ID);
         Published : Natural := 0;
         Failed : Natural := 0;
         Skipped : Natural := 0;
      begin
         for Index in 1 .. Length (Refs) loop
            declare
               Item : constant Stabbypossum_JSON.Value := Get (Refs, Index);
               Line : constant String :=
                 (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                  then String'(Stabbypossum_JSON.Get (Item)) else "");
               Target_User : Stabbypossum_Storage.User;
            begin
               if not Stabbypossum_Notification_Ref_Helpers.Decodes (Line) then
                  Skipped := Skipped + 1;
                  Stabbypossum_Log.Warn_XULF
                    (Context => "local-delivery.inbound",
                     Event   => "notification-ref-skipped",
                     Reason  => "notification-ref-malformed",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
                       & Stabbypossum_Log.Field ("object-id", ID)
                       & Stabbypossum_Log.Field ("ref-bytes", Natural'Image (Line'Length))
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "uid,parent-job-id,object-id,ref-bytes,retry");
               elsif not Stabbypossum_Storage.Open_User
                 (Config,
                  Stabbypossum_Notification_Ref_Helpers.Ref_UID (Line),
                  Target_User)
                 or else not Publish_Notification_Delete
                   (Target_User,
                    Stabbypossum_Notification_Ref_Helpers.Ref_Identity (Line))
               then
                  Failed := Failed + 1;
               else
                  Published := Published + 1;
               end if;
            end;
         end loop;

         Stabbypossum_Log.Info_XULF
           (Context => "local-delivery.inbound",
            Event   => "notification-deletes",
            Reason  => (if Failed = 0 then "normal-flow"
                        else "notification-delete-publication-failed"),
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 1,
            Site    => "xulf-9c4e2a17-5b3d-4f81-a6e0-2d7f8b1c3e54",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
              & Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field ("refs", Natural'Image (Length (Refs)))
              & Stabbypossum_Log.Field ("published", Natural'Image (Published))
              & Stabbypossum_Log.Field ("skipped", Natural'Image (Skipped))
              & Stabbypossum_Log.Field ("failed", Natural'Image (Failed))
              & Stabbypossum_Log.Field
                ("retry", (if Failed = 0 then "false" else "true")),
            Required_Fields =>
              "uid,parent-job-id,object-id,refs,published,skipped,failed,retry");
         return Failed = 0;
      end Publish_Notification_Deletes;

      function Notification_Type return String is
      begin
         if To_String (Notify_Type) = "Like" then
            return "favourite";
         elsif To_String (Notify_Type) = "Dislike" then
            return "dislike";
         elsif To_String (Notify_Type) = "EmojiReact" then
            return "reaction";
         elsif To_String (Notify_Type) = "Announce" then
            return "reblog";
         elsif To_String (Notify_Type) = "Follow" then
            return "follow";
         elsif To_String (Notify_Type) = "FollowRequest" then
            return "follow_request";
         elsif To_String (Notify_Type) = "Move" then
            return "move";
         elsif To_String (Notify_Type) = "Block" then
            return "block";
         elsif To_String (Notify_Type) = "BlockAttempt" then
            return "block_attempt";
         elsif To_String (Notify_Type) = "Undo"
           and then To_String (Notify_Utype) = "Follow"
         then
            return "unfollow";
         elsif To_String (Notify_Type) = "Create" then
            return "mention";
         elsif To_String (Notify_Type) = "Update"
           and then To_String (Notify_Utype) = "Question"
         then
            return "poll";
         end if;
         return "";
      end Notification_Type;

      function Notification_Date return String is
         Published : constant String :=
           (if String_Field (Message, "published") /= ""
            then String_Field (Message, "published")
            else String_Field (Object, "published"));
         Epoch : constant Ada.Calendar.Time :=
           Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      begin
         if Published /= "" then
            return Published;
         elsif Stabbypossum_Spool_Helpers.Valid_V2_Queue_ID
           (Parent_Order_Key)
         then
            return ISO_UTC_At
              (Epoch
               + Duration
                 (Stabbypossum_Spool_Helpers.Parse_V2_Queue_ID
                    (Parent_Order_Key).Timestamp_Us) / 1_000_000.0);
         end if;
         --  Defensive only: business workers supply a V2 parent order key.
         --  Keeping the fallback constant makes retry payloads canonical.
         return "1970-01-01T00:00:00Z";
      exception
         when others =>
            return "1970-01-01T00:00:00Z";
      end Notification_Date;

      --  The identity of a notification about a post rather than about one
      --  activity: the post without its fragment, then one fragment with
      --  the kind and a digest of who and the whole post.  A local-delivery
      --  identity holds a single '#'.
      function Post_Identity (Who, Post, Kind : String) return String is
         Fragment : constant Natural := Ada.Strings.Fixed.Index (Post, "#");
      begin
         return (if Fragment = 0 then Post
                 else Post (Post'First .. Fragment - 1))
           & "#" & Kind & "-" & GNAT.MD5.Digest (Who & " " & Post);
      end Post_Identity;

      function Publish_Notification return Boolean is
         Kind : constant String := Notification_Type;
         --  A mention is the post: the same comment comes once from its
         --  author and once more in the Announce of each community it is
         --  in, every time under another activity id.  A like or a boost
         --  is who did it to which post: liked again after an Undo, or
         --  relayed by Lemmy as both announce/create and announce/page.
         Identity : constant String :=
           (if Kind = "mention" and then To_String (Notify_Objid) /= ""
            then Post_Identity ("", To_String (Notify_Objid), Kind)
            elsif Kind in "favourite" | "reblog"
              and then To_String (Notify_Objid) /= ""
            then Post_Identity
              (To_String (Notify_Actor), To_String (Notify_Objid), Kind)
            --  One a day for each signer: Blocks made up with a new id
            --  each would otherwise fill the list.
            --  The day is ours: the sender's "published" could change it.
            elsif Kind = "block_attempt"
            then To_String (Notify_Actor) & "#block_attempt-"
                 & Ada.Calendar.Formatting.Image (Ada.Calendar.Clock) (1 .. 10)
            elsif Activity_ID /= "" and then Activity_ID /= "unknown"
            then Activity_ID
            else To_String (Notify_Actor) & "#" & To_String (Notify_Objid)
                 & "#" & Kind);
         Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
           Stabbypossum_Local_Delivery.User_Target
             (User, Stabbypossum_Local_Delivery.Notifications_Timeline);
         Entry_Key : Unbounded_String;
         Projection : Stabbypossum_JSON.Value := Create_Object;
         Account : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
         Status_Object : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
         Status_Projection : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      begin
         if not Has_User or else not Do_Notify or else Kind = ""
           --  Nobody reads a feed account's notifications
           --  (doc/feed-actors.md); none are kept.
           or else User.Feed
         then
            return True;
         elsif not Resolve_Local_Key (Target, Identity, True, Entry_Key) then
            return False;
         end if;
         Account := Stabbypossum_Status_Projection.Build_Remote_Account
           (Config, To_String (Notify_Actor));
         if Stabbypossum_JSON.Kind (Account) /= Stabbypossum_JSON.Object_Value then
            return False;
         end if;
         Stabbypossum_JSON.Set_Field (Projection, "id", Parent_Order_Key);
         Stabbypossum_JSON.Set_Field (Projection, "type", Kind);
         --  A forged Block's date is ours: the sender would choose it.
         if Kind = "block_attempt" then
            declare
               Now : constant String :=
                 Ada.Calendar.Formatting.Image (Ada.Calendar.Clock);
            begin
               Stabbypossum_JSON.Set_Field
                 (Projection, "created_at",
                  Now (1 .. 10) & "T" & Now (12 .. 19) & ".000Z");
            end;
         else
            Stabbypossum_JSON.Set_Field
              (Projection, "created_at", Notification_Date);
         end if;
         Stabbypossum_JSON.Set_Field (Projection, "account", Account);
         if Kind = "reaction" then
            --  Retain the bounded, sanitized reaction evidence consumed by
            --  notification clients, without persisting the whole activity.
            declare
               Tag_Value : constant Stabbypossum_JSON.Value := Object_Field (Message, "tag");
               Tags : constant Stabbypossum_JSON.Value :=
                 (if Stabbypossum_JSON.Kind (Tag_Value) = Stabbypossum_JSON.Array_Value
                  then Stabbypossum_JSON.Get (Tag_Value) else Stabbypossum_JSON.Create_Array);
            begin
               if String_Field (Message, "content") /= "" then
                  Stabbypossum_JSON.Set_Field (Projection, "emoji", String_Field (Message, "content"));
               end if;
               for Index in 1 .. Length (Tags) loop
                  declare
                     Tag : constant Stabbypossum_JSON.Value := Get (Tags, Index);
                     Icon : constant Stabbypossum_JSON.Value := Object_Field (Tag, "icon");
                  begin
                     if String_Field (Tag, "type") = "Emoji" then
                        if String_Field (Tag, "name") /= "" then
                           Stabbypossum_JSON.Set_Field (Projection, "emoji", String_Field (Tag, "name"));
                        end if;
                        if String_Field (Icon, "url") /= "" then
                           Stabbypossum_JSON.Set_Field (Projection, "emoji_url", String_Field (Icon, "url"));
                        end if;
                        exit;
                     end if;
                  end;
               end loop;
            end;
         end if;
         --  Account events (follow, block, move) point at the actor, not at a
         --  status: building a status projection from an actor document only
         --  fails with an error line.
         if Kind = "block_attempt"
           and then To_String (Notify_Objid) /= ""
           and then To_String (Notify_Objid) /= To_String (Notify_Actor)
         then
            --  Who it claimed to be, when not who signed it.
            Stabbypossum_JSON.Set_Field
              (Projection, "instance_claimed_actor", To_String (Notify_Objid));
         end if;
         if Kind not in "follow" | "follow_request" | "unfollow" | "block"
                      | "block_attempt" | "move"
           and then To_String (Notify_Objid) /= ""
           and then Stabbypossum_Storage.Get_Object
             (Config, To_String (Notify_Objid), Status_Object)
         then
            Status_Projection := Stabbypossum_Status_Projection.Timeline.For_Timeline
              (Config, User, Status_Object);
            if Stabbypossum_JSON.Kind (Status_Projection) = Stabbypossum_JSON.Object_Value then
               Stabbypossum_JSON.Set_Field (Projection, "status", Status_Projection);
               if not Stabbypossum_Notification_Ref_Helpers.Valid_Ref
                 (To_String (User.UID), Identity)
               then
                  Stabbypossum_Log.Warn_XULF
                    (Context => "local-delivery.inbound",
                     Event   => "notification-ref-skipped",
                     Reason  => "notification-identity-not-referable",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
                       & Stabbypossum_Log.Field ("entry-id", Identity)
                       & Stabbypossum_Log.Field ("object-id", To_String (Notify_Objid))
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "uid,parent-job-id,entry-id,object-id,retry");
               elsif not Stabbypossum_Storage.Add_Notification_Ref
                 (Config, To_String (Notify_Objid), To_String (User.UID),
                  Identity)
               then
                  Stabbypossum_Log.Error_XULF
                    (Context => "local-delivery.inbound",
                     Event   => "notification-ref-failed",
                     Reason  => "notification-ref-append-failed",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
                       & Stabbypossum_Log.Field ("entry-id", Identity)
                       & Stabbypossum_Log.Field ("object-id", To_String (Notify_Objid))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields =>
                       "uid,parent-job-id,entry-id,object-id,retry");
                  return False;
               end if;
            end if;
         end if;
         return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
           (Base            => To_String (Config.Basedir),
            UID             => To_String (User.UID),
            Parent_Job_ID   => Parent_Job_ID,
            Timeline        => Stabbypossum_Local_Delivery.Notifications_Timeline,
            Operation       => Stabbypossum_Local_Delivery.Upsert_Operation,
            Entry_Key       => To_String (Entry_Key),
            Mutation_Key    => Parent_Order_Key,
            Entry_ID        => Identity,
            --  A notification is about one activity: that is its durable
            --  identity.  Binding it to the status (or, for account events,
            --  to the actor) made every second notification about the same
            --  post or actor an object-alias conflict.  The status itself
            --  travels inside the projection.
            Object_ID       => Identity,
            Revision        => Stabbypossum_Status_Projection.Revision (Projection),
            Projection_Type => Stabbypossum_Local_Delivery.Notification_Projection,
            Projection      => Projection);
      end Publish_Notification;

      function Is_Serious_Inbound_Activity return Boolean is
         Object_ID_Value : constant String := Object_ID (Object);
         Target_ID_Value : constant String :=
           Object_ID (Object_Field (Message, "target"));
         Supported : constant Boolean :=
           Matches
             (Type_Name,
              "Accept|Announce|Block|Create|Delete|EmojiReact|Flag|Follow|"
              & "Like|Move|Undo|Update");
         Required_Fields : constant Boolean :=
           Stabbypossum_ActivityPub_Helpers.Has_Required_Activity_Fields
             (Type_Name      => Type_Name,
              Actor          => Actor,
              ID             => Activity_ID,
              Object_Present => Object_ID_Value /= "",
              Target_Present => Target_ID_Value /= "");
      begin
         if not Has_User
           or else not Signature_Verified
           or else not Has_HTTP_Proof_Context
           or else To_String (Key_ID) = ""
           or else Actor /= To_String (Key_ID)
           or else not Supported
           or else not Required_Fields
         then
            return False;
         end if;

         if Type_Name = "Create" then
            return Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
              and then
                Stabbypossum_ActivityPub_Helpers.Is_Known_Object_Type (Utype)
              and then Matches
                (Utype, "Note|Article|Question|Audio|Video|Event")
              and then Attributed_To (Object) = To_String (Key_ID)
              and then
                Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                  (Object_ID_Value);
         elsif Type_Name = "Update" then
            return Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
              and then Matches
                (Utype,
                 "Person|Service|Application|Group|Note|Page|Article|Video|Audio|"
                 & "Event|Question")
              and then
                Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                  (Object_ID_Value)
              and then
                (if Matches
                   (Utype, "Note|Page|Article|Video|Audio|Event|Question")
                 then Attributed_To (Object) = To_String (Key_ID)
                 else Object_ID_Value = Actor);
         elsif Type_Name = "Move" then
            return
              Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                (Object_ID_Value)
              and then
                Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                  (Target_ID_Value);
         elsif Type_Name = "Flag" then
            return Stabbypossum_JSON.Kind (Object) /= Stabbypossum_JSON.Null_Value;
         elsif Type_Name = "Delete" then
            declare
               Stored : Stabbypossum_JSON.Value;
               Stored_Actor : Unbounded_String := Null_Unbounded_String;
            begin
               if not Stabbypossum_Storage.Get_Object
                 (Config, Object_ID_Value, Stored)
               then
                  return False;
               end if;
               Stored_Actor := To_Unbounded_String (Attributed_To (Stored));
               return Stored_Actor /= Null_Unbounded_String
                 and then To_String (Stored_Actor) = To_String (Key_ID)
                 and then
                   (not Is_Local_URL (Config, Object_ID_Value)
                    or else Is_Message_Mine (User, Object_ID_Value));
            end;
         elsif Type_Name = "Undo" then
            return Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
              and then Matches
                (Utype, "Announce|Block|EmojiReact|Follow|Like")
              and then String_Field (Object, "actor") = To_String (Key_ID)
              and then
                Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                  (Object_ID_Value);
         else
            return
              Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                (Object_ID_Value);
         end if;
      end Is_Serious_Inbound_Activity;

      function User_Disposition
        (Relevant       : Boolean;
         Opaque_Allowed : Boolean;
         Serious        : Boolean) return
           Stabbypossum_Inbound_Disposition_Helpers.Disposition_Plan
      is
         Request_Host : constant String :=
           Stabbypossum_URL_Helpers.Normalize_Host
             (String_Field (Request, "host"));
         Canonical_Host : constant String :=
           Stabbypossum_URL_Helpers.Normalize_Host (To_String (Config.Host));
         Alias_Request : constant Boolean :=
           Request_Host /= ""
           and then Request_Host /= Canonical_Host
           and then Stabbypossum_Webfinger_Aliases.Host_Is_Configured_Alias
             (Config, Request_Host);
      begin
         return Stabbypossum_Inbound_Disposition_Helpers.Decide
           ((Stage => Stabbypossum_Inbound_Disposition_Helpers.User_S2S_Routing,
             Authority =>
               (if Alias_Request
                then Stabbypossum_Inbound_Disposition_Helpers.Alias_Authority
                else Stabbypossum_Inbound_Disposition_Helpers
                  .Canonical_Authority),
             Activity =>
               Stabbypossum_Inbound_Disposition_Helpers.Classify_Activity
                 (Type_Name),
             Structurally_Valid =>
               Stabbypossum_JSON.Kind (Message) = Stabbypossum_JSON.Object_Value and then Actor /= "",
             Already_Processed => False,
             Audience => Inbound_Audience (Message, Object, Actor),
             Targets_Local_Alias =>
               Stabbypossum_Webfinger_Aliases
                 .Activity_Targets_User_Alias (User, Message),
             Relevant_To_Local_User => Relevant,
             Explicit_Local_Citation =>
               Recipients_Contain (Config, Message, User)
               or else Recipients_Contain (Config, Object, User),
             Manually_Nuked_Instance =>
               Stabbypossum_Storage.Is_Instance_Manually_Blocked
                 (Config, Actor),
             Automatically_Nuked =>
               Stabbypossum_Storage.Is_Instance_Automatically_Blocked
                 (Config, Actor),
             Serious_Activity => Serious,
             Opaque_Signal_Allowed => Opaque_Allowed,
             Has_Parent => In_Reply_To (Object) /= ""));
      end User_Disposition;

      procedure Log_User_Disposition
        (Plan : Stabbypossum_Inbound_Disposition_Helpers.Disposition_Plan)
      is
      begin
         Stabbypossum_Log.Debug_XULF
           (Context => "queue.disposition",
            Event   => "selected",
            Reason  =>
              Stabbypossum_Inbound_Disposition_Helpers.Decision_Reason'Image
                (Plan.Reason),
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 1,
            Site    => "xulf-3f802010-5d57-42c0-8f32-88e9b671ed8f",
            Extra   =>
              Stabbypossum_Log.Field ("action", "route-user-input")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("activity-type", Type_Name)
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field
                ("audience",
                 Stabbypossum_Inbound_Disposition_Helpers.Audience_Class'Image
                   (Inbound_Audience (Message, Object, Actor)))
              & Stabbypossum_Log.Field
                ("home-public", Boolean'Image (Plan.Home_Public))
              & Stabbypossum_Log.Field
                ("home-private", Boolean'Image (Plan.Home_Private))
              & Stabbypossum_Log.Field
                ("notification", Boolean'Image (Plan.Notification))
              & Stabbypossum_Log.Field
                ("protocol-state", Boolean'Image (Plan.Protocol_State))
              & Stabbypossum_Log.Field
                ("outcome",
                 Stabbypossum_Inbound_Disposition_Helpers.Terminal_Outcome'Image
                   (Plan.Outcome))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,activity-id,activity-type,actor,audience,home-public,"
              & "home-private,notification,protocol-state,outcome,retry");
      end Log_User_Disposition;
   begin
      if Stabbypossum_JSON.Kind (Message) /= Stabbypossum_JSON.Object_Value or else Actor = "" then
         Stabbypossum_Log.Debug_XULF
           (Context => "queue.input",
            Event   => "malformed",
            Reason  => "bad-actor",
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 5308,
            Site    => "xulf-95a6276f-360e-4e28-9ab7-2bda95ddfc60",
            Extra   =>
              Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field
                ("message-kind", Stabbypossum_JSON.Value_Kind'Image
                   (Stabbypossum_JSON.Kind (Message)))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "type,actor,message-kind,retry");
         return Fatal_Error;
      end if;

      if Matches (Type_Name, "Add|View|Read|Remove") then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.input",
            Event   => "drop",
            Reason  => "ignored-type",
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 5333,
            Site    => "xulf-97165c00-ac5d-4100-9eb1-1ec9d5905ace",
            Extra   =>
              Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "type,retry");
         if not Stabbypossum_Storage.Archive_Ignored (Config, Message) then
            Stabbypossum_Log.Error_XULF
              (Context => "queue.input",
               Event   => "archive-failed",
               Reason  => "ignored-type-archive-failed",
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 5611,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "archive-ignored")
                 & Stabbypossum_Log.Field ("type", Type_Name)
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                 & Stabbypossum_Log.Field ("retry", "true"));
         end if;
         return Fatal_Error;
      end if;

      if Type_Name = "EmojiReact" and then Config.Disable_EmojiReact then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.input",
            Event   => "drop",
            Reason  => "disabled-emojireact",
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 5356,
            Site    => "xulf-6b0d2873-b4b5-4856-a775-24b0e1c2864d",
            Extra   =>
              Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "actor,type,retry");
         return Processed;
      end if;

      if Type_Name = "Delete" then
         declare
            Target : constant String := Object_ID (Object);
         begin
            if not Stabbypossum_Storage.Object_Exists (Config, Actor)
              or else Target = ""
              or else not Stabbypossum_Storage.Object_Exists (Config, Target)
            then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "unknown-delete-target",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5378,
                  Site    => "xulf-2a9f561c-8ba0-4fae-8a4a-b9a4050c9e90",
                  Extra   =>
                    Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("object", Target)
                    & Stabbypossum_Log.Field
                      ("actor-known",
                       Boolean'Image
                         (Stabbypossum_Storage.Object_Exists (Config, Actor)))
                    & Stabbypossum_Log.Field
                      ("object-known",
                       Boolean'Image
                         (Target /= ""
                          and then Stabbypossum_Storage.Object_Exists
                            (Config, Target)))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "actor,object,actor-known,object-known,retry");
               --  Nothing of it is held here: the Delete is done, not
               --  broken.  Instances announce every account they delete.
               return Processed;
            end if;
         end;
      end if;

      if Stabbypossum_Storage.Object_Exists (Config, Actor) then
         declare
            Ignored : constant Boolean :=
              Stabbypossum_Storage.Get_Object (Config, Actor, Actor_Object);
         begin
            null;
         end;
      elsif not Has_User then
         declare
            Status : constant Integer :=
              Stabbypossum_S2S_HTTP.Actor_Request_Unsigned
                (Config, Actor, Actor_Object);
         begin
            if Status = 404 or else Status = 410 or else Status < 0 then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "actor-fetch-final",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5419,
                  Site    => "xulf-5943fbeb-affc-46b8-a40c-3643915fc9c3",
                  Extra   =>
                    Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("scope", "shared")
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("status", Status_Image (Status))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "scope,actor,status,retry");
               return Fatal_Error;
            elsif not (Status >= 200 and then Status <= 299) then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.input",
                  Event   => "propagate",
                  Reason  => "actor-fetch-transient",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5433,
                  Site    => "xulf-7c599beb-32f5-4c13-bdbd-513a41c1aec8",
                  Extra   =>
                    Stabbypossum_Log.Field ("scope", "shared")
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("status", Status_Image (Status))
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "scope,actor,status,retry");
               return Propagate_To_Users;
            end if;
         end;
      else
         declare
            Status : constant Integer :=
              Stabbypossum_S2S_HTTP.Actor_Request
                (Config, User, Actor, Actor_Object);
         begin
            if Status = 404 or else Status = 410 or else Status < 0 then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "actor-fetch-final",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5455,
                  Site    => "xulf-c876bada-1ba9-4b65-a0bb-8e501bd10912",
                  Extra   =>
                    Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("scope", "user")
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("status", Status_Image (Status))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "scope,actor,status,retry");
               return Fatal_Error;
            elsif not (Status >= 200 and then Status <= 299) then
               Stabbypossum_Log.Warn_XULF
                 (Context => "queue.input",
                  Event   => "retry",
                  Reason  => "actor-fetch-transient",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5469,
                  Site    => "xulf-b5751388-0cd8-4574-99b5-8e1a28f763b1",
                  Extra   =>
                    Stabbypossum_Log.Field ("scope", "user")
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("status", Status_Image (Status))
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "scope,actor,status,retry");
               return Transient_Error;
            end if;
         end;
      end if;

      if Verified_Key_ID = "" and then Has_HTTP_Proof_Context
      then
         declare
            Error  : Stabbypossum_Storage.Text;
         begin
            if not Stabbypossum_S2S_HTTP.Check_Signature
              (Config, User, Request, Key_ID, Error)
            then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "bad-signature",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5495,
                  Site    => "xulf-dde191bc-d5df-4772-9e4b-0223420722fb",
                  Extra   =>
                    Stabbypossum_Log.Field ("scope", "user")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("error", To_String (Error))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "scope,uid,actor,type,activity-id,error,retry");
               if not Stabbypossum_Storage.Archive_Ignored
                 (Config, Message)
               then
                  Stabbypossum_Log.Error_XULF
                    (Context => "queue.input",
                     Event   => "archive-failed",
                     Reason  => "bad-signature-archive-failed",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 6040,
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "archive-ignored")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("type", Type_Name)
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field ("retry", "true"));
               end if;
               return Fatal_Error;
            end if;

            Signature_Verified := True;

         end;
      end if;

      if not Has_User then
         return Propagate_To_Users;
      end if;

      declare
         Relevant : constant Boolean :=
           Is_Message_For_User (Config, User, Message);
         Plan : constant Stabbypossum_Inbound_Disposition_Helpers
           .Disposition_Plan :=
             User_Disposition
               (Relevant       => Relevant,
                Opaque_Allowed => True,
                Serious        => False);
      begin
         if not Relevant then
            Log_User_Disposition (Plan);
            return Processed;
         end if;
      end;

      if Is_Serious_Inbound_Activity then
         declare
            Policy_Result : constant Integer :=
              Stabbypossum_Storage.Instance_Handle_Signed_Activity
                (Config, Actor);
            Remote_Host : constant String :=
              Stabbypossum_URL_Helpers.Normalize_Host
                (Stabbypossum_URL_Helpers.Hostname_From_URL (Actor));
         begin
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.input",
               Event   => "instance-policy-proof",
               Reason  =>
                 (if Policy_Result = -1 then "policy-state-update-failed"
                  elsif Policy_Result = -2 then "automatic-state-unchanged"
                  else "serious-signed-activity-observed"),
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 6767,
               Site    => "xulf-6cc00e6a-a3d9-45d0-afd2-e702d0b205a1",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "keep-instance-state")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("remote-host", Remote_Host)
                 & Stabbypossum_Log.Field ("type", Type_Name)
                 & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                 & Stabbypossum_Log.Field ("result", Policy_Result)
                 & Stabbypossum_Log.Field
                   ("retry",
                    (if Policy_Result = -1 then "true" else "false")),
               Required_Fields =>
                 "action,uid,actor,remote-host,type,activity-id,result,"
                 & "retry");
            if Policy_Result = -1 then
               Deferred ("policy-result", "in-01");
               return Transient_Error;
            end if;
         end;
      end if;

      declare
         Plan : constant Stabbypossum_Inbound_Disposition_Helpers
           .Disposition_Plan :=
             User_Disposition
               (Relevant       => True,
                --  Opacity no longer refuses anything arriving: what an
                --  opaque instance sends was held at reception and is
                --  being worked because its due date came, so the
                --  penalty is already paid.  Refusing it here as well
                --  would charge twice for the same standing.
                Opaque_Allowed => True,
                Serious        => Is_Serious_Inbound_Activity);
      begin
         Log_User_Disposition (Plan);

         if Plan.Outcome /=
           Stabbypossum_Inbound_Disposition_Helpers.Dispatch
         then
            --  Every other empty/rejecting disposition must be enforced
            --  here too, not only the opaque-quarantine case handled above.
            --  Most importantly Manual_Instance_Nuke: a durable-spool retry
            --  reaches this exact point after the one-time HTTP-boundary
            --  nuke check in stabbypossum_activitypub.adb has already passed
            --  (the message was accepted while the source instance was
            --  still clean), so "manual nuke always wins" (RULES.md)
            --  requires this retry path to re-check disposition rather than
            --  only log it. Is_Total guarantees a non-Dispatch Plan carries
            --  no Home/Notification/Federated/Protocol-State effect, so
            --  returning here, before the activity-type dispatch below,
            --  blocks every such effect regardless of which rejection
            --  reason applies (alias-authority rules included).
            --
            --  Unsupported_Activity is the one Rejected reason that, before
            --  this gate existed, still fell through to the dispatcher's
            --  final "else" branch and got best-effort archived via
            --  Archive_Ignored rather than silently vanishing. Preserve
            --  that exact archival behavior here so this gate only removes
            --  the bug (unenforced rejections) without also removing the
            --  existing residual-preservation contract for unrecognized
            --  activity types.
            if Plan.Reason =
              Stabbypossum_Inbound_Disposition_Helpers.Unsupported_Activity
            then
               if not Stabbypossum_Storage.Archive_Ignored (Config, Message)
               then
                  Stabbypossum_Log.Error_XULF
                    (Context => "queue.input",
                     Event   => "archive-failed",
                     Reason  => "unsupported-type-archive-failed",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "archive-ignored")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("type", Type_Name)
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field ("retry", "true"));
               end if;

               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "unsupported-type",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 1,
                  Site    => "xulf-42ef05bc-6e81-488b-9819-5e37acc5fef2",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,type,activity-id,retry");
               return Processed;
            end if;

            if Plan.Reason in
              Stabbypossum_Inbound_Disposition_Helpers.Manual_Instance_Nuke
              | Stabbypossum_Inbound_Disposition_Helpers.Automatic_Instance_Nuke
            then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.disposition",
                  Event   => "rejected",
                  Reason  =>
                    (if Plan.Reason =
                       Stabbypossum_Inbound_Disposition_Helpers
                         .Automatic_Instance_Nuke
                     then "automatic-instance-nuke"
                     else "manual-instance-nuke"),
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 1,
                  Site    => "xulf-9a2f6d41-7c3e-4b58-8e1d-5f0a3c7b2e96",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("activity-type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,activity-type,activity-id,retry");
            end if;
            Stabbypossum_Log.Info_XULF
              (Context => "queue.disposition",
               Event   => "rejected",
               Reason  =>
                 Stabbypossum_Inbound_Disposition_Helpers.Decision_Reason'Image
                   (Plan.Reason),
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 1,
               Site    => "xulf-9c6a7e3d-9a5b-47a8-8a1b-2f5f0a02d6e1",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "reject-user-input")
                 & Stabbypossum_Log.Field ("direction", "inbound-s2s")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field
                   ("remote-host",
                    Stabbypossum_URL_Helpers.Normalize_Host
                      (Stabbypossum_URL_Helpers.Hostname_From_URL (Actor)))
                 & Stabbypossum_Log.Field ("activity-type", Type_Name)
                 & Stabbypossum_Log.Field ("object-type", Utype)
                 & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                 & Stabbypossum_Log.Field
                   ("outcome",
                    Stabbypossum_Inbound_Disposition_Helpers.Terminal_Outcome'Image
                      (Plan.Outcome))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,direction,uid,actor,remote-host,activity-type,"
                 & "object-type,activity-id,outcome,retry");
            return Processed;
         end if;
      end;

      if (Type_Name = "Create" or else Type_Name = "Update")
        and then Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
        and then Hashtag_Blocked (User, Object)
      then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.input",
            Event   => "drop",
            Reason  => "blocked-hashtag",
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 5657,
            Site    => "xulf-58d7ad6b-8624-58fa-8b7a-075464a8954a",
            Extra   =>
              Stabbypossum_Log.Field ("scope", "user")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "scope,uid,actor,type,activity-id,retry");
         return Processed;
      end if;

      --  A blocked or muted actor (manually, or automatically after repeated
      --  410s / a remote Block) reaches neither Home nor Notifications: not
      --  with posts, nor with likes, reactions, boosts or follows.  Its
      --  Undo/Delete still apply, so state it already left behind is cleaned.
      if Type_Name in "Create" | "Update" | "Like" | "Dislike" | "EmojiReact"
                    | "Announce" | "Follow" | "Flag" | "Move"
        and then Stabbypossum_Storage.Is_Silenced (User, Actor)
      then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.input",
            Event   => "drop",
            Reason  => "muted-actor",
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 5665,
            Site    => "xulf-e474c8ca-b62f-5ddd-8ef0-9f164dc07545",
            Extra   =>
              Stabbypossum_Log.Field ("scope", "user")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "scope,uid,actor,type,activity-id,retry");
         return Processed;
      end if;

      if Boolean_Field (User_Config (User), "drop_dm_from_unknown")
        and then Type_Name = "Create"
        and then Utype = "Note"
        and then not Is_Public (Message)
        and then not
          (Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value and then Is_Public (Object))
        and then not Stabbypossum_Storage.Is_Following (User, Actor)
      then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.input",
            Event   => "drop",
            Reason  => "unknown-dm-sender",
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 5678,
            Site    => "xulf-1ec048d6-95d0-52df-b557-a47cecb0ad91",
            Extra   =>
              Stabbypossum_Log.Field ("scope", "user")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "scope,uid,actor,type,activity-id,retry");
         return Processed;
      end if;

      if Config.Min_Account_Age > 0 then
         declare
            Actor_Date : constant String :=
              String_Field (Actor_Object, "published");
         begin
            if Actor_Date /= "" then
               declare
                  Suspicious : constant Ada.Calendar.Time :=
                    Ada.Calendar.Time_Of (2000, 2, 8, 0.0);
                  Actor_Time : constant Ada.Calendar.Time :=
                    Parse_ISO_UTC (Actor_Date);
                  Age        : constant Duration :=
                    Ada.Calendar.Clock - Actor_Time;
               begin
                  if Actor_Time < Suspicious then
                     Stabbypossum_Log.Info_XULF
                       (Context => "queue.input",
                        Event   => "drop",
                        Reason  => "suspicious-actor-date",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 5698,
                        Site    => "xulf-b2b80adf-e633-5a84-a9d1-c4e4803a8cd3",
                        Extra   =>
                          Stabbypossum_Log.Field ("scope", "user")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("type", Type_Name)
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("published", Actor_Date)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "scope,uid,actor,type,activity-id,published,retry");
                     return Processed;
                  elsif Age < Duration (Config.Min_Account_Age) then
                     Stabbypossum_Log.Info_XULF
                       (Context => "queue.input",
                        Event   => "drop",
                        Reason  => "young-actor",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 5705,
                        Site    => "xulf-a07bc9b1-ceee-548a-b557-6be8ad681948",
                        Extra   =>
                          Stabbypossum_Log.Field ("scope", "user")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("type", Type_Name)
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("published", Actor_Date)
                          & Stabbypossum_Log.Field
                            ("min-age-seconds",
                             Duration'Image
                               (Duration (Config.Min_Account_Age)))
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "scope,uid,actor,type,activity-id,published,min-age-seconds,retry");
                     return Processed;
                  end if;
               exception
                  when E : others =>
                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.input",
                        Event   => "actor-date-unparseable",
                        Reason  => "actor-published-parse-failed",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 5711,
                        Site    => "xulf-a22e6b4b-78ee-5e26-b1e7-7f40d108457c",
                        Extra   =>
                          Stabbypossum_Log.Field ("scope", "user")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("type", Type_Name)
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("published", Actor_Date)
                          & Stabbypossum_Log.Field
                            ("error", Ada.Exceptions.Exception_Information (E))
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "scope,uid,actor,type,activity-id,published,error,retry");
               end;
            else
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.input",
                  Event   => "actor-cache-skipped",
                  Reason  => "actor-object-missing-id",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5608,
                  Site    => "xulf-f1593862-6a21-41cd-955f-7d5af031ee12",
                  Extra   =>
                    Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "actor,type,activity-id,retry");
            end if;
         end;
      end if;

      --  Someone User follows, or who follows User, was heard from: not
      --  a silent follow.
      if Stabbypossum_Storage.Is_Following (User, Actor)
        or else Stabbypossum_Storage.Is_Follower (User, Actor)
      then
         Stabbypossum_Graph_Repair.Heard (Config, User, Actor);
      end if;

      if Type_Name = "Follow" then
         declare
            Follow_ID : constant String := String_Field (Message, "id");
         begin
            if Follow_ID = "" then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.input",
                  Event   => "malformed",
                  Reason  => "follow-missing-id",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5629,
                  Site    => "xulf-bc3db041-a0a9-426e-bfb5-f3e13936e879",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,type,activity-id,retry");
            elsif not Stabbypossum_Storage.Is_Follower (User, Actor) then
               declare
                  --  A feed account takes every follower: it has no
                  --  one to protect (doc/feed-actors.md).
                  Gate_Disabled : constant Boolean :=
                    User.Feed
                    or else Boolean_Field
                      (User_Config (User), "disable_follow_maturity_gate");
               begin
                  if Stabbypossum_Follow_Maturity_Helpers.Gate_Enabled
                    (Gate_Disabled)
                  then
                     declare
                        Evaluation : constant
                          Stabbypossum_Follow_Maturity.Evaluation_Result :=
                            Stabbypossum_Follow_Maturity.Evaluate
                              (Config, User, Actor, Actor_Object);
                     begin
                        if Evaluation.Decision =
                          Stabbypossum_Follow_Maturity_Helpers.Retry
                        then
                           Stabbypossum_Log.Info_XULF
                             (Context => "queue.follow-maturity",
                              Event   => "retry",
                              Reason  => "outbox-evaluation-transient",
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 6984,
                              Site    =>
                                "xulf-4610676c-5264-4974-913f-9bf8755cdefa",
                              Extra   =>
                                Stabbypossum_Log.Field
                                  ("action", "evaluate-follow-actor")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field
                                  ("activity-id", Follow_ID)
                                & Stabbypossum_Log.Field
                                  ("authored-posts",
                                   Evaluation.Authored_Posts)
                                & Stabbypossum_Log.Field
                                  ("required-posts",
                                   Stabbypossum_Follow_Maturity_Helpers
                                     .Required_Authored_Posts)
                                & Stabbypossum_Log.Field
                                  ("last-status", Evaluation.Last_Status)
                                & Stabbypossum_Log.Field ("retry", "true"),
                              Required_Fields =>
                                "action,uid,actor,activity-id,authored-posts,"
                                & "required-posts,last-status,retry");
                           return Transient_Error;
                        elsif Evaluation.Decision =
                          Stabbypossum_Follow_Maturity_Helpers.Insufficient
                        then
                           declare
                              Block_Result : constant Integer :=
                                Stabbypossum_Storage.Account_Block_Record
                                  (Config,
                                   User,
                                   Actor,
                                   Stabbypossum_Account_Block_Helpers
                                     .Follow_Maturity_Failed);
                           begin
                              Stabbypossum_Log.Debug_XULF
                                (Context => "queue.follow-maturity",
                                 Event   => "blocked",
                                 Reason  => "authored-posts-below-threshold",
                                 File    =>
                                   "src/activitypub/stabbypossum_queue_inbound.adb",
                                 Line    => 7024,
                                 Site    =>
                                   "xulf-f0699049-ad0a-4482-9315-7a33dc57ddbe",
                                 Extra   =>
                                   Stabbypossum_Log.Field
                                     ("action", "block-follow-actor")
                                   & Stabbypossum_Log.Field
                                     ("uid", To_String (User.UID))
                                   & Stabbypossum_Log.Field ("actor", Actor)
                                   & Stabbypossum_Log.Field
                                     ("activity-id", Follow_ID)
                                   & Stabbypossum_Log.Field
                                     ("authored-posts",
                                      Evaluation.Authored_Posts)
                                   & Stabbypossum_Log.Field
                                     ("required-posts",
                                      Stabbypossum_Follow_Maturity_Helpers
                                        .Required_Authored_Posts)
                                   & Stabbypossum_Log.Field
                                     ("block-result", Block_Result)
                                   & Stabbypossum_Log.Field
                                     ("retry",
                                      (if Block_Result = 0
                                       then "false"
                                       else "true")),
                                 Required_Fields =>
                                   "action,uid,actor,activity-id,"
                                   & "authored-posts,required-posts,"
                                   & "block-result,retry");
                              if Block_Result /= 0 then
                                 Deferred ("block-result", "in-02");
                                 return Transient_Error;
                              end if;
                              return Processed;
                           end;
                        end if;
                     end;
                  else
                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.follow-maturity",
                        Event   => "bypass",
                        Reason  => "disabled-by-recipient",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 7067,
                        Site    =>
                          "xulf-a015cab4-d655-4941-9854-026e799a0e98",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("action", "evaluate-follow-actor")
                          & Stabbypossum_Log.Field
                            ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field
                            ("activity-id", Follow_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "action,uid,actor,activity-id,retry");
                  end if;
               end;

               if not Stabbypossum_Storage.Object_Exists (Config, Actor) then
                  declare
                     Actor_Object : Stabbypossum_JSON.Value;
                     Actor_Status : constant Integer :=
                       Stabbypossum_S2S_HTTP.Actor_Request
                         (Config, User, Actor, Actor_Object);
                  begin
                     --  Actor_Request stores what it fetched: the second
                     --  write found the file there and failed, and every
                     --  Follow from someone new waited for its retry.
                     if Actor_Status >= 200 and then Actor_Status <= 299
                       and then Stabbypossum_JSON.Kind (Actor_Object) = Stabbypossum_JSON.Object_Value
                       and then not Stabbypossum_Storage.Object_Exists (Config, Actor)
                       and then not Stabbypossum_Storage.Add_Object
                         (Config, Actor, Actor_Object)
                     then
                        Deferred ("add-object-actor", "in-03");
                        return Transient_Error;
                     end if;
                  end;
               end if;

               if User.Approve_Followers then
                  if not Stabbypossum_Storage.Add_Pending_Follower
                    (User, Actor, Message)
                  then
                     Deferred ("add-pending-follower", "in-04");
                     return Transient_Error;
                  end if;

                  --  A request, not a follow: the reader answers it.
                  Mark_Notify (Event_Type => "FollowRequest", Objid => Follow_ID);
               else
                  declare
                     Follow_Message : Stabbypossum_JSON.Value := Copy_JSON (Message);
                     Reply : constant Stabbypossum_JSON.Value :=
                       Msg_Accept (User, Follow_Message, Actor);
                  begin
                     if not Post_Message_To_Actor
                       (Config, User, Actor, Reply)
                     then
                        Deferred ("post-message-to-actor", "in-05");
                        return Transient_Error;
                     end if;

                     if not Stabbypossum_JSON.Has_Field (Follow_Message, "published") then
                        Stabbypossum_JSON.Set_Field (Follow_Message, "published", ISO_UTC_Now);
                     end if;

                     if not Stabbypossum_Storage.Object_Exists (Config, Follow_ID)
                       and then not Stabbypossum_Storage.Add_Object
                         (Config, Follow_ID, Follow_Message)
                     then
                        Deferred ("add-object", "in-06");
                        return Transient_Error;
                     end if;

                     if not Stabbypossum_Storage.Add_Follower
                       (Config, User, Actor)
                     then
                        Deferred ("add-follower", "in-07");
                        return Transient_Error;
                     end if;

                     Mark_Notify (Objid => Follow_ID);
                  end;
               end if;
            else
               --  A follower who follows again lost our Accept, and waits
               --  for it: answer once more, as Mastodon does.
               if not Post_Message_To_Actor
                 (Config, User, Actor,
                  Msg_Accept (User, Copy_JSON (Message), Actor))
               then
                  Deferred ("post-message-to-actor", "in-08");
                  return Transient_Error;
               end if;
            end if;
         end;
      elsif Type_Name = "Undo" then
         declare
            --  A like or a boost notifies under who did it to which post
            --  (Publish_Notification); one from before that, under its id.
            Undone : constant String :=
              Object_ID (Object_Field (Object, "object"));
            Kind   : constant String :=
              (if Utype = "Like" and then not Is_Emoji_Reaction (Object)
               then "favourite"
               elsif Utype = "Announce" then "reblog"
               else "");
         begin
            if Matches (Utype, "Like|EmojiReact|Announce|Dislike")
              and then (not Publish_Notification_Delete
                          (User, String_Field (Object, "id"))
                        or else (Kind /= "" and then Undone /= ""
                                 and then not Publish_Notification_Delete
                                   (User, Post_Identity
                                            (Actor, Undone, Kind))))
            then
               Deferred ("publish-notification-delete", "in-09");
               return Transient_Error;
            end if;
         end;

         if Utype = "Block" then
            --  The None their Block wrote stays until a person removes
            --  it (doc/block-rules.md, invariant 3).
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.input",
               Event   => "undo-block-kept",
               Reason  => "none-removed-by-hand-only",
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 1,
               Site    => "xulf-5c37c080-6779-4de5-8adf-65c743125b72",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,actor,activity-id,retry");
         elsif Utype = "Follow" or else Stabbypossum_JSON.Kind (Object) /= Stabbypossum_JSON.Object_Value then
            declare
               Target : constant String := Object_Target (Object);
            begin
               if Target = To_String (User.Actor)
                 or else Target = To_String (User.Actor_Alt)
               then
                  if Stabbypossum_Storage.Is_Follower (User, Actor) then
                     if not Stabbypossum_Storage.Delete_Follower (User, Actor) then
                        Deferred ("delete-follower", "in-10");
                        return Transient_Error;
                     end if;

                     Mark_Notify (Objid => Actor);
                  elsif Stabbypossum_Storage.Is_Pending_Follower (User, Actor) then
                     if not Stabbypossum_Storage.Delete_Pending_Follower
                       (User, Actor)
                     then
                        Deferred ("delete-pending-follower", "in-11");
                        return Transient_Error;
                     end if;
                  end if;
               end if;
            end;
         elsif Utype = "Dislike" then
            declare
               Target : constant String := Object_Target (Object);
            begin
               if Target /= ""
                 and then not Deliver_Counter
                   (Target, Stabbypossum_Local_Delivery_Helpers.Remove_Dislike,
                    Stabbypossum_Counter_Delivery.Handle_Of (Config, Actor))
               then
                  Deferred ("deliver-counter", "in-12");
                  return Transient_Error;
               end if;
            end;
         elsif Utype = "Like" then
            declare
               Target : constant String := Object_Target (Object);
               Reaction_ID : constant String := String_Field (Object, "id");
               Content : constant String := String_Field (Object, "content");
            begin
               if Target /= "" then
                  if Is_Emoji_Reaction (Object)
                    and then Content /= ""
                    and then Content /= Black_Heart_Suit_UTF8
                  then
                     if not Stabbypossum_Storage.Delete_Emoji_React
                       (Config, Target, Reaction_ID)
                     then
                        Deferred ("delete-emoji-react", "in-13");
                        return Transient_Error;
                     end if;
                  elsif not Stabbypossum_Storage.Unadmire_Object
                    (Config, Target, Actor, True)
                  then
                     Deferred ("unadmire-object", "in-14");
                     return Transient_Error;
                  elsif not Deliver_Counter
                    (Target, Stabbypossum_Local_Delivery_Helpers.Remove_Star,
                     Stabbypossum_Counter_Delivery.Handle_Of (Config, Actor))
                  then
                     Deferred ("deliver-counter", "in-15");
                     return Transient_Error;
                  end if;
               end if;
            end;
         elsif Utype = "EmojiReact" then
            declare
               Target : constant String := Object_Target (Object);
               Reaction_ID : constant String := String_Field (Object, "id");
               Content : constant String := String_Field (Object, "content");
            begin
               if Target /= ""
                 and then Content /= ""
                 and then Content /= Black_Heart_Suit_UTF8
                 and then not Stabbypossum_Storage.Delete_Emoji_React
                   (Config, Target, Reaction_ID)
               then
                  Deferred ("delete-emoji-react", "in-16");
                  return Transient_Error;
               end if;
            end;
         elsif Utype = "Announce" then
            declare
               Target : constant String := Object_Target (Object);
            begin
               if Target /= ""
                 and then not Stabbypossum_Storage.Unadmire_Object
                   (Config, Target, Actor, False)
               then
                  Deferred ("unadmire-object", "in-17");
                  return Transient_Error;
               elsif not Deliver_Counter
                 (Target, Stabbypossum_Local_Delivery_Helpers.Remove_Reblog,
                  Stabbypossum_Counter_Delivery.Handle_Of (Config, Actor))
               then
                  Deferred ("deliver-counter", "in-18");
                  return Transient_Error;
               --  The boost's own entry in Home goes with it.
               elsif not Publish_Timeline_Delete
                 (User, Object_ID (Object), False,
                  Stabbypossum_Local_Delivery.Home_Timeline)
               then
                  Deferred ("publish-timeline-delete", "in-19");
                  return Transient_Error;
               end if;
            end;
         end if;
      elsif Type_Name = "Create" then
         if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value then
            declare
               ID : constant String := String_Field (Object, "id");
               Atto : constant String := Attributed_To (Object);
               Reply_ID : constant String :=
                 In_Reply_To (Object);
               Stored : Boolean := False;
            begin
               if ID /= "" then
                  if Matches (Utype, "Note|Article")
                    and then Atto = ""
                  then
                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.input",
                        Event   => "malformed",
                        Reason  => "create-missing-attributed-to",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 5778,
                        Site    => "xulf-7ecc8ecd-ef76-480a-86b8-eb8620b57d20",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("type", Type_Name)
                          & Stabbypossum_Log.Field ("object-type", Utype)
                          & Stabbypossum_Log.Field ("object-id", ID)
                          & Stabbypossum_Log.Field
                            ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "uid,actor,type,object-type,object-id,"
                          & "activity-id,retry");
                  elsif Matches (Utype, "Note|Article")
                    and then Reply_ID /= ""
                    and then Stabbypossum_Storage.Is_Hidden
                      (User, Reply_ID)
                  then
                     Stabbypossum_Log.Info_XULF
                       (Context => "queue.input",
                        Event   => "drop",
                        Reason  => "reply-to-hidden",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 5801,
                        Site    => "xulf-39bf8427-ca4d-41a6-88e0-3619f9cc6bfb",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("type", Type_Name)
                          & Stabbypossum_Log.Field ("object-type", Utype)
                          & Stabbypossum_Log.Field ("object-id", ID)
                          & Stabbypossum_Log.Field ("in-reply-to", Reply_ID)
                          & Stabbypossum_Log.Field
                            ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "uid,actor,type,object-type,object-id,"
                          & "in-reply-to,activity-id,retry");
                  elsif Matches
                    (Utype, "Note|Article")
                    and then Content_Match (Config, Object)
                  then
                     Stabbypossum_Log.Info_XULF
                       (Context => "queue.input",
                        Event   => "drop",
                        Reason  => "content-filter",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 5824,
                        Site    => "xulf-3080620d-0f16-4a7e-8a89-e544eb5cc098",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("type", Type_Name)
                          & Stabbypossum_Log.Field ("object-type", Utype)
                          & Stabbypossum_Log.Field ("object-id", ID)
                          & Stabbypossum_Log.Field
                            ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "uid,actor,type,object-type,object-id,"
                          & "activity-id,retry");
                  elsif Matches
                    (Utype, "Note|Article|Question|Audio|Video|Event")
                    and then Atto /= ""
                    and then Atto /= To_String (Key_ID)
                  then
                     -- The HTTP-signature signer is not the account this
                     -- Create claims the object is attributed to. Trusting
                     -- pushed content in this state lets any actor forge
                     -- an object naming an arbitrary third party as its
                     -- author (content/impersonation spoofing). Unlike an
                     -- Update, there is no already-stored object to
                     -- refetch and reconcile against, so the safe response
                     -- is to drop the object rather than store it under an
                     -- attribution its signer cannot back.
                     Stabbypossum_Log.Info_XULF
                       (Context => "queue.input",
                        Event   => "drop",
                        Reason  => "create-attributed-to-key-mismatch",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 7321,
                        Site    => "xulf-4d7a9c2e-6b3f-4a81-9d5c-8e1f6a3b7c92",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("key-id", To_String (Key_ID))
                          & Stabbypossum_Log.Field ("attributed-to", Atto)
                          & Stabbypossum_Log.Field ("object-type", Utype)
                          & Stabbypossum_Log.Field ("object-id", ID)
                          & Stabbypossum_Log.Field
                            ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "uid,actor,key-id,attributed-to,object-type,"
                          & "object-id,activity-id,retry");
                  elsif Matches
                    (Utype, "Note|Article|Question|Audio|Video|Event")
                  then
                     declare
                        Stored_Object : constant Stabbypossum_JSON.Value :=
                          Stabbypossum_Remote_Emoji_Content.Import_Remote_Emoji_Tags (Config, Object);
                        Existing : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
                        Evidence : Stabbypossum_Delete_Evidence.Evidence_State;
                        Action : Stabbypossum_Delete_Evidence_Helpers.Upsert_Action;
                     begin
                        --  The quoted post is in the store before this
                        --  status is: the timeline entry published below
                        --  is sealed, and shows only what it found.
                        if Matches (Utype, "Note|Article") then
                           declare
                              --  The names the quote goes by: FEP-044f
                              --  (Mastodon), Fedibird, Misskey.
                              Quoted_ID : constant String :=
                                (if String_Field (Object, "quote") /= ""
                                 then String_Field (Object, "quote")
                                 elsif String_Field (Object, "quoteUri") /= ""
                                 then String_Field (Object, "quoteUri")
                                 elsif String_Field (Object, "quoteUrl") /= ""
                                 then String_Field (Object, "quoteUrl")
                                 else String_Field (Object, "_misskey_quote"));
                           begin
                              --  A quoted post already stored is not asked
                              --  for again: the copy of this Create for the
                              --  federated timeline stored it, and the next
                              --  copy found the file there and failed, retry
                              --  after retry, until it was given up.
                              if Quoted_ID'Length >= 8
                                and then not Stabbypossum_Storage.Object_Exists
                                  (Config, Quoted_ID)
                                and then
                                  (Quoted_ID
                                     (Quoted_ID'First .. Quoted_ID'First + 7)
                                   = "https://"
                                   or else
                                     (Quoted_ID'Length >= 7
                                      and then Quoted_ID
                                        (Quoted_ID'First .. Quoted_ID'First + 6)
                                      = "http://"))
                              then
                                 declare
                                    Quoted_Post : Stabbypossum_JSON.Value;
                                    Status : constant Integer :=
                                      Stabbypossum_S2S_HTTP.ActivityPub_Request
                                        (Config, User, Quoted_ID, Quoted_Post);
                                 begin
                                    if Status >= 200 and then Status <= 299 then
                                       if not Stabbypossum_Storage.Object_Exists
                                         (Config, Quoted_ID)
                                         and then not Stabbypossum_Storage.Add_Object
                                           (Config, Quoted_ID, Quoted_Post)
                                       then
                                          Deferred ("add-object-quoted", "in-20");
                                          return Transient_Error;
                                       end if;
                                    end if;

                                    Stabbypossum_Log.Debug_XULF
                                      (Context => "queue.input",
                                       Event   => "quote-fetch",
                                       Reason  => "quoted-post-fetch",
                                       File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                                       Line    => 5895,
                                       Site    => "xulf-eff48ce7-a1b2-4c90-8d50-315f6d6ec124",
                                       Extra   =>
                                         Stabbypossum_Log.Field
                                           ("uid", To_String (User.UID))
                                         & Stabbypossum_Log.Field ("actor", Actor)
                                         & Stabbypossum_Log.Field
                                           ("object-id", ID)
                                         & Stabbypossum_Log.Field
                                           ("quoted-id", Quoted_ID)
                                         & Stabbypossum_Log.Field
                                           ("status", Status_Image (Status))
                                         & Stabbypossum_Log.Field ("retry", "false"),
                                       Required_Fields =>
                                         "uid,actor,object-id,quoted-id,"
                                         & "status,retry");
                                 end;
                              end if;
                           end;
                        end if;

                        Stabbypossum_Delete_Evidence.Probe
                          (Config, ID, Existing, Evidence);
                        Action := Stabbypossum_Delete_Evidence_Helpers.Decide_Upsert
                          (Evidence, Is_Create => True);
                        if Action = Stabbypossum_Delete_Evidence_Helpers.Retry_Upsert
                        then
                           Deferred ("delete-evidence-retry-upsert", "in-21");
                           return Transient_Error;
                        elsif Action =
                            Stabbypossum_Delete_Evidence_Helpers.Reject_Upsert
                          or else
                            (Evidence = Stabbypossum_Delete_Evidence.Evidence_Live
                             and then Stabbypossum_Delete_Evidence.Owner_Of
                               (Existing) /= Atto)
                        then
                           null;
                        elsif (Evidence = Stabbypossum_Delete_Evidence.Evidence_Absent
                               and then not Stabbypossum_Storage.Add_Object
                                 (Config, ID, Stored_Object))
                          or else not Publish_Content_Upsert
                            ((if Evidence = Stabbypossum_Delete_Evidence.Evidence_Live
                              then Existing else Stored_Object))
                        then
                           Deferred ("publish-content-upsert", "in-22");
                           return Transient_Error;
                        else
                           Stored := True;
                        end if;
                     end;
                  end if;

                  if Stored and then Matches (Utype, "Note|Article") then
                     if Reply_ID /= "" then
                        declare
                           Ignored : constant Integer :=
                             Timeline_Request (Config, User, Reply_ID);
                           Parent : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
                           Parent_Present : constant Boolean :=
                             Stabbypossum_Storage.Get_Object
                               (Config, Reply_ID, Parent)
                             and then Matches
                               (Object_Type (Parent),
                                "Note|Article|Question|Audio|Video|Event");
                           Keep_Parent : constant Boolean :=
                             Stabbypossum_Timeline_Helpers.Parent_Home_Required
                               (Local_ID =>
                                  Stabbypossum_Timeline_Helpers.Is_Local_Object_ID
                                    (ID, To_String (User.Actor),
                                     To_String (User.Actor_Alt)),
                                Keep_Replied_Posts => Config.Keep_Replied_Posts,
                                Parent_Local =>
                                  Stabbypossum_Timeline_Helpers.Is_Local_Object_ID
                                    (Reply_ID, To_String (User.Actor),
                                     To_String (User.Actor_Alt)),
                                Parent_Present => Parent_Present);
                        begin
                           if Keep_Parent and then not Publish_Content_Upsert (Parent)
                           then
                              Deferred ("publish-content-upsert", "in-23");
                              return Transient_Error;
                           elsif not Deliver_Counter
                             (Reply_ID,
                              Stabbypossum_Local_Delivery_Helpers.Add_Reply, ID)
                           then
                              Deferred ("deliver-counter", "in-24");
                              return Transient_Error;
                           end if;
                           Stabbypossum_Log.Debug_XULF
                             (Context => "queue.reply-parent",
                              Event   => "retention-decision",
                              Reason  =>
                                (if Keep_Parent then "parent-home-enqueued"
                                 else "parent-home-not-required"),
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 1,
                              Site    => "xulf-738bb936-3c2b-4b40-bbb2-f163df08832c",
                              Extra   =>
                                Stabbypossum_Log.Field ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("object-id", ID)
                                & Stabbypossum_Log.Field ("parent-id", Reply_ID)
                                & Stabbypossum_Log.Field
                                  ("parent-present", Boolean'Image (Parent_Present))
                                & Stabbypossum_Log.Field
                                  ("keep-parent", Boolean'Image (Keep_Parent))
                                & Stabbypossum_Log.Field ("request-status", Ignored)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields =>
                                "uid,object-id,parent-id,parent-present,"
                                & "keep-parent,request-status,retry");
                        end;
                     end if;

                     if String_Field (Object, "name") /= ""
                       and then Reply_ID /= ""
                       and then not Update_Question
                         (Config, User, Reply_ID, Parent_Job_ID, Parent_Order_Key)
                     then
                        Deferred ("update-question", "in-25");
                        return Transient_Error;
                     end if;
                  end if;

                  if Stored
                    and then Matches (Utype, "Note|Article")
                    and then String_Field (Object, "name") = ""
                    and then
                      (Recipients_Contain (Config, Message, User)
                       or else Recipients_Contain (Config, Object, User))
                  then
                     Mark_Notify (Objid => ID);
                  end if;
               end if;
            end;
         end if;
      elsif Type_Name = "Accept" then
         declare
            Object_ID_Value : constant String := Object_ID (Object);
            Is_Follow_Accept : constant Boolean :=
              Utype = "Follow"
              or else
                (Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.String_Value
                 and then Is_Local_URL (Config, Object_ID_Value)
                 and then Ends_With (Object_ID_Value, "/Follow"));
         begin
            if Is_Follow_Accept then
               if Stabbypossum_Storage.Is_Following (User, Actor)
                 and then
                   (not Stabbypossum_Storage.Add_Following
                      (Config, User, Actor, Message)
                    or else not Stabbypossum_Storage.Enqueue_Collect_Outbox
                      (User, Actor))
               then
                  Deferred ("enqueue-collect-outbox", "in-26");
                  return Transient_Error;
               end if;
            elsif Utype = "Create" then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.input",
                  Event   => "ignored",
                  Reason  => "accept-create",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 5959,
                  Site    => "xulf-acc2b7fc-8e7c-4698-afea-7de87aba1514",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Type_Name)
                    & Stabbypossum_Log.Field ("object-type", Utype)
                    & Stabbypossum_Log.Field ("object-id", Object_ID_Value)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "uid,actor,type,object-type,object-id,activity-id,retry");
            else
               if not Stabbypossum_Storage.Archive_Ignored
                 (Config, Message)
               then
                  Deferred ("archive-ignored", "in-27");
                  return Transient_Error;
               end if;
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "ignored",
                  Reason  => "accept-unsupported-object-type",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 6557,
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "archive-ignored")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Type_Name)
                    & Stabbypossum_Log.Field ("object-type", Utype)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"));
            end if;
         end;
      elsif Type_Name = "Reject" then
         --  The answer "no" to a follow of ours: the follow is gone.  For a
         --  group this is leaving it.  It used to be refused at the door,
         --  so a rejected follow looked unanswered for ever.
         declare
            Object_ID_Value : constant String := Object_ID (Object);
            Is_Follow_Reject : constant Boolean :=
              Utype = "Follow"
              or else
                (Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.String_Value
                 and then Is_Local_URL (Config, Object_ID_Value)
                 and then Ends_With (Object_ID_Value, "/Follow"));
         begin
            if Is_Follow_Reject
              and then Stabbypossum_Storage.Is_Following (User, Actor)
            then
               if not Stabbypossum_Storage.Delete_Following (User, Actor) then
                  Deferred ("delete-following", "in-28");
                  return Transient_Error;
               end if;
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "follow-rejected",
                  Reason  => "remote-rejected-our-follow",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,retry");
            end if;
         end;
      elsif Type_Name = "Dislike" then
         declare
            Target : constant String := Object_ID (Object);
         begin
            if Target /= "" then
               if not Deliver_Counter
                 (Target, Stabbypossum_Local_Delivery_Helpers.Add_Dislike,
                  Stabbypossum_Counter_Delivery.Handle_Of (Config, Actor))
               then
                  Deferred ("deliver-counter", "in-29");
                  return Transient_Error;
               elsif Is_Message_Mine (User, Target) then
                  Mark_Notify (Objid => Target);
               end if;
            end if;
         end;
      elsif Type_Name = "Like" or else Type_Name = "EmojiReact" then
         declare
            Target : constant String := Object_ID (Object);
         begin
            if Target /= "" then
               if Is_Emoji_Reaction (Message) then
                  if not Stabbypossum_Storage.Add_Emoji_React
                    (Config,
                     Target,
                     Stabbypossum_Remote_Emoji_Content.Import_Remote_Emoji_Tags
                       (Config, Emoji_Reaction_Object (User, Message)))
                  then
                     Deferred ("add-emoji-react", "in-30");
                     return Transient_Error;
                  end if;

                  if Is_Message_Mine (User, Target) then
                     Mark_Notify ("EmojiReact", "(null)", Target);
                  end if;
               elsif not Stabbypossum_Storage.Admire_Object
                 (Config, Target, Actor, True)
               then
                  Deferred ("admire-object", "in-31");
                  return Transient_Error;
               elsif not Deliver_Counter
                 (Target, Stabbypossum_Local_Delivery_Helpers.Add_Star,
                  Stabbypossum_Counter_Delivery.Handle_Of (Config, Actor))
               then
                  Deferred ("deliver-counter", "in-32");
                  return Transient_Error;
               elsif Is_Message_Mine (User, Target) then
                  Mark_Notify (Objid => Target);
               end if;
            end if;
         end;
      elsif Type_Name = "Announce" then
         declare
            Target : constant String := Object_ID (Object);
            Announced : Stabbypossum_JSON.Value;
         begin
            if Stabbypossum_Block_Rules.Is_Announced_Ban
                 (Is_Block_Inside => Object_Type (Object) = "Block",
                  Signer          =>
                    (if Signature_Verified then To_String (Key_ID) else ""),
                  Announcer       => Actor,
                  Target          => Object_ID (Object_Field (Object, "target")))
              and then Leave_Banning_Community
                (Actor, Object_ID (Object_Field (Object, "object")))
            then
               --  A delete that failed is logged at ERR and tried again.
               if Stabbypossum_Storage.Is_Following (User, Actor) then
                  Deferred ("delete-following-failed", "in-33");
                  return Transient_Error;
               end if;
            elsif Target = "" then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.input",
                  Event   => "malformed",
                  Reason  => "announce-missing-object",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 6015,
                  Site    => "xulf-58b5ccf7-ea50-497b-a14f-d1844b692833",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,type,activity-id,retry");
            elsif Stabbypossum_Groups.Federation.Is_Relayed_Activity
              (Object_Type (Object))
            then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "announce-of-activity",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 1,
                  Site    => "xulf-04121f98-54c4-4455-9001-ea6076ce22ec",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Object_Type (Object))
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,type,activity-id,retry");
            elsif Stabbypossum_Storage.Is_Silenced (User, Actor)
              and then not Is_Message_Mine (User, Target)
            then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "announce-muted-actor",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 6147,
                  Site    => "xulf-dcfc2883-974e-5bbf-8e7a-758c7199ea02",
                  Extra   =>
                    Stabbypossum_Log.Field ("scope", "user")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("target", Target)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "scope,uid,actor,target,activity-id,retry");
            else
               declare
                  Canonical_Target : Stabbypossum_Storage.Text;
                  Embedded_Content : Stabbypossum_JSON.Value;
                  Embedded_Result :
                    Stabbypossum_Groups.Federation.Embedded_Group_Result;
                  Fetch_Status : Integer := 0;
               begin
                  Stabbypossum_Groups.Federation.Resolve_Embedded_Announce
                    (Stabbypossum_Group_Port.For_Reader (Config, User),
                     Actor,
                     Object,
                     Embedded_Content,
                     Canonical_Target,
                     Embedded_Result);

                  if Embedded_Result =
                    Stabbypossum_Groups.Federation.Embedded_Validated
                  then
                     if Content_Match (Config, Embedded_Content)
                       or else Hashtag_Blocked (User, Embedded_Content)
                     then
                        Embedded_Result :=
                          Stabbypossum_Groups.Federation.Embedded_Rejected;
                        Stabbypossum_Log.Info_XULF
                          (Context => "queue.input",
                           Event   => "drop",
                           Reason  => "announce-content-filtered",
                           File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                           Line    => 1,
                           Site    => "xulf-2d7f4b91-6c3e-4a85-b0d2-9e1a7c5f3b48",
                           Extra   =>
                             Stabbypossum_Log.Field ("uid", To_String (User.UID))
                             & Stabbypossum_Log.Field ("actor", Actor)
                             & Stabbypossum_Log.Field
                               ("target", To_String (Canonical_Target))
                             & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                             & Stabbypossum_Log.Field ("retry", "false"),
                           Required_Fields => "uid,actor,target,activity-id,retry");
                     else
                        declare
                           Imported : constant Stabbypossum_JSON.Value :=
                             Stabbypossum_Remote_Emoji_Content
                               .Import_Remote_Emoji_Tags
                                 (Config, Embedded_Content);
                           Existing : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
                           Evidence :
                             Stabbypossum_Delete_Evidence.Evidence_State;
                           Action :
                             Stabbypossum_Delete_Evidence_Helpers.Upsert_Action;
                           Imported_Owner : constant String :=
                             Stabbypossum_Delete_Evidence.Owner_Of (Imported);
                        begin
                           Stabbypossum_Delete_Evidence.Probe
                             (Config,
                              To_String (Canonical_Target),
                              Existing,
                              Evidence);
                           Action :=
                             Stabbypossum_Delete_Evidence_Helpers.Decide_Upsert
                               (Evidence, Is_Create => True);

                           if Action =
                             Stabbypossum_Delete_Evidence_Helpers.Retry_Upsert
                           then
                              Embedded_Result :=
                                Stabbypossum_Groups.Federation
                                  .Embedded_Store_Failed;
                           elsif Action =
                             Stabbypossum_Delete_Evidence_Helpers.Reject_Upsert
                             or else
                               (Evidence =
                                  Stabbypossum_Delete_Evidence.Evidence_Live
                                and then
                                  (Imported_Owner = ""
                                   or else
                                     Stabbypossum_Delete_Evidence.Owner_Of
                                       (Existing) /= Imported_Owner))
                           then
                              --  A durable Tombstone, or a canonical object
                              --  owned by somebody else, must win over a
                              --  delayed/replayed embedded Announce.
                              Embedded_Result :=
                                Stabbypossum_Groups.Federation
                                  .Embedded_Rejected;
                           elsif Evidence =
                               Stabbypossum_Delete_Evidence.Evidence_Absent
                             and then not Stabbypossum_Storage.Add_Object
                               (Config,
                                To_String (Canonical_Target),
                                Imported)
                           then
                              Embedded_Result :=
                                Stabbypossum_Groups.Federation
                                  .Embedded_Store_Failed;
                           else
                              Embedded_Result :=
                                Stabbypossum_Groups.Federation.Embedded_Stored;
                           end if;
                        end;
                     end if;
                  end if;

                  if Embedded_Result =
                    Stabbypossum_Groups.Federation.Embedded_Store_Failed
                  then
                     Deferred ("embedded-store-failed", "in-34");
                     return Transient_Error;
                  elsif Embedded_Result =
                    Stabbypossum_Groups.Federation.Embedded_Not_Applicable
                    --  An id we never fetch (Bridgy's .../at://...) is not
                    --  asked for: the boost is dropped below, in one line.
                    and then Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL
                      (Target)
                  then
                     Fetch_Status := Timeline_Request_Canonical
                       (Config, User, Target, Canonical_Target);
                  elsif Embedded_Result =
                    Stabbypossum_Groups.Federation.Embedded_Fetch_Origin
                  then
                     --  A group's post hosted elsewhere is read from where
                     --  it lives, not from the group's copy of it.
                     Fetch_Status := Timeline_Request_Canonical
                       (Config, User, To_String (Canonical_Target),
                        Canonical_Target);
                  end if;

                  if Embedded_Result /=
                    Stabbypossum_Groups.Federation.Embedded_Rejected
                    and then Stabbypossum_Storage.Get_Object
                    (Config, To_String (Canonical_Target), Announced)
                  then
                     declare
                        Effective_Target : constant String :=
                          To_String (Canonical_Target);
                        Original_Actor : constant String :=
                          Attributed_To (Announced);
                        Original_Actor_Object : Stabbypossum_JSON.Value;
                        Original_Actor_Status : Integer;
                        Relay_Actor : constant String :=
                          To_String (Config.Baseurl) & "/relay";
                        Relay_Activity : constant String :=
                          Relay_Actor & "/";
                        From_Group : constant Boolean :=
                          Stabbypossum_Groups.Federation.Community_Of
                            (Stabbypossum_Group_Port.For_Reader (Config, User),
                             Announced, Actor) /= "";
                        --  A community announces every post and comment
                        --  made in it, ours too: that is how it hands them
                        --  to its members, not a boost, and counts as none.
                        Group_Relays : constant Boolean :=
                          Stabbypossum_Groups.Federation.Community_Of
                            (Stabbypossum_Group_Port.For_Reader (Config, User),
                             Announced, Actor) = Actor;
                     begin
                        if Original_Actor = "" then
                           Stabbypossum_Log.Info_XULF
                             (Context => "queue.input",
                              Event   => "drop",
                              Reason  => "announce-missing-attributed-to",
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 6185,
                              Site    => "xulf-1b9b62ba-8470-523c-9a2b-c78a6146dadc",
                              Extra   =>
                                Stabbypossum_Log.Field ("scope", "user")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field
                                  ("target", Effective_Target)
                                & Stabbypossum_Log.Field
                                  ("activity-id", Activity_ID)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields =>
                                "scope,uid,actor,target,activity-id,retry");
                        elsif Stabbypossum_Storage.Is_Silenced
                          (User, Original_Actor)
                        then
                           Stabbypossum_Log.Info_XULF
                             (Context => "queue.input",
                              Event   => "drop",
                              Reason  => "announce-about-muted-actor",
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 6192,
                              Site    => "xulf-84a914d6-0be8-58ef-91a2-032630c20687",
                              Extra   =>
                                Stabbypossum_Log.Field ("scope", "user")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field
                                  ("original-actor", Original_Actor)
                                & Stabbypossum_Log.Field
                                  ("target", Effective_Target)
                                & Stabbypossum_Log.Field
                                  ("activity-id", Activity_ID)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields =>
                                "scope,uid,actor,original-actor,target,activity-id,retry");
                        else
                           Original_Actor_Status :=
                             Stabbypossum_S2S_HTTP.Actor_Request
                               (Config,
                                User,
                                Original_Actor,
                                Original_Actor_Object);

                           --  A group's post whose author cannot be read is
                           --  shown all the same, under the author's address:
                           --  a community's posts come from everywhere, and
                           --  the group already answered for it.
                           if (Original_Actor_Status < 200
                               or else Original_Actor_Status > 299)
                             and then From_Group
                           then
                              Stabbypossum_Log.Info_XULF
                                (Context => "queue.input",
                                 Event   => "author-unavailable",
                                 Reason  => "group-post-shown-without-author",
                                 File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                                 Line    => 1,
                                 Site    => "xulf-7a3c1e58-2f94-4d06-b8e1-5c9d0a6f4e27",
                                 Extra   =>
                                   Stabbypossum_Log.Field
                                     ("uid", To_String (User.UID))
                                   & Stabbypossum_Log.Field ("actor", Actor)
                                   & Stabbypossum_Log.Field
                                     ("original-actor", Original_Actor)
                                   & Stabbypossum_Log.Field
                                     ("status", Original_Actor_Status)
                                   & Stabbypossum_Log.Field
                                     ("target", Effective_Target)
                                   & Stabbypossum_Log.Field ("retry", "false"),
                                 Required_Fields =>
                                   "uid,actor,original-actor,status,target,retry");
                           end if;

                           if (Original_Actor_Status < 200
                               or else Original_Actor_Status > 299)
                             and then not From_Group
                           then
                              Stabbypossum_Log.Info_XULF
                                (Context => "queue.input",
                                 Event   => "drop",
                                 Reason  => "announce-actor-fetch-failed",
                                 File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                                 Line    => 6206,
                                 Site    => "xulf-483c919b-c5f5-5081-bfcb-d5a739460412",
                                 Extra   =>
                                   Stabbypossum_Log.Field ("scope", "user")
                                   & Stabbypossum_Log.Field
                                     ("uid", To_String (User.UID))
                                   & Stabbypossum_Log.Field ("actor", Actor)
                                   & Stabbypossum_Log.Field
                                     ("original-actor", Original_Actor)
                                   & Stabbypossum_Log.Field
                                     ("status",
                                      Integer'Image (Original_Actor_Status))
                                   & Stabbypossum_Log.Field
                                     ("target", Effective_Target)
                                   & Stabbypossum_Log.Field
                                     ("activity-id", Activity_ID)
                                   & Stabbypossum_Log.Field ("retry", "false"),
                                 Required_Fields =>
                                   "scope,uid,actor,original-actor,status,target,activity-id,retry");
                           elsif String_Field (Announced, "type") = "Tombstone"
                           then
                              --  A boost of a post deleted here, by its
                              --  author or by the administrator: nothing
                              --  to show, and nothing to note on it.
                              Stabbypossum_Log.Info_XULF
                                (Context => "queue.input",
                                 Event   => "drop",
                                 Reason  => "announce-of-deleted-post",
                                 File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                                 Line    => 6230,
                                 Site    => "xulf-d5840f3d-a76c-416e-bdee-3d5466d0b6c1",
                                 Extra   =>
                                   Stabbypossum_Log.Field
                                     ("uid", To_String (User.UID))
                                   & Stabbypossum_Log.Field
                                     ("target", Effective_Target)
                                   & Stabbypossum_Log.Field
                                     ("activity-id", Activity_ID)
                                   & Stabbypossum_Log.Field ("retry", "false"),
                                 Required_Fields =>
                                   "uid,target,activity-id,retry");
                           elsif Actor /= Relay_Actor
                             and then not Group_Relays
                             and then not Stabbypossum_Storage.Admire_Object
                               (Config, Effective_Target, Actor, False)
                           then
                              Deferred ("admire-object", "in-35");
                              return Transient_Error;
                           elsif (if Actor /= Relay_Actor
                                    and then not From_Group
                                    and then not Is_Message_Mine
                                      (User, Effective_Target)
                                  then not Publish_Reblog_Upsert
                                         (Message, Announced)
                                  else not Publish_Content_Upsert
                                         (Announced, Actor))
                           then
                              Deferred ("publish-content-upsert", "in-36");
                              return Transient_Error;
                           elsif Actor /= Relay_Actor
                             and then not Group_Relays
                             and then not Deliver_Counter
                               (Effective_Target,
                                Stabbypossum_Local_Delivery_Helpers.Add_Reblog,
                                Stabbypossum_Counter_Delivery.Handle_Of
                                  (Config, Actor))
                           then
                              Deferred ("deliver-counter", "in-37");
                              return Transient_Error;
                           elsif Group_Relays
                             and then not Deliver_Counter
                               (In_Reply_To (Announced),
                                Stabbypossum_Local_Delivery_Helpers.Add_Reply,
                                Effective_Target)
                           then
                              Deferred ("deliver-counter", "in-38");
                              return Transient_Error;
                           else
                              declare
                                 Community : constant String :=
                                   Stabbypossum_Groups.Federation.Community_Of
                                     (Stabbypossum_Group_Port.For_Reader
                                        (Config, User),
                                      Announced, Actor);
                              begin
                                 Followed_Hashtag_Distribute
                                   (Config, Announced,
                                    Parent_Job_ID, Parent_Order_Key);
                                 if Community /= ""
                                   and then String_Field (Announced, "name") = ""
                                   and then Recipients_Contain
                                     (Config, Announced, User)
                                 then
                                    --  A comment in a community addressed to
                                    --  this reader -- a reply, a mention --
                                    --  is from the person who wrote it.
                                    Mark_Notify
                                      (Event_Type  => "Create",
                                       Event_Utype => Object_Type (Announced),
                                       Objid       => Effective_Target,
                                       Event_Actor => Original_Actor);
                                 end if;
                              end;

                              if Effective_Target /= ""
                                and then not Group_Relays
                                and then Is_Message_Mine
                                  (User, Effective_Target)
                                and then not Starts_With
                                  (String_Field (Message, "id"),
                                   Relay_Activity)
                              then
                                 Mark_Notify (Objid => Effective_Target);
                              end if;
                           end if;
                        end if;
                     end;
                  elsif Embedded_Result /=
                    Stabbypossum_Groups.Federation.Embedded_Rejected
                  then
                     Stabbypossum_Log.Info_XULF
                       (Context => "queue.input",
                        Event   => "drop",
                        Reason  => "announce-object-unavailable",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 6244,
                        Site    => "xulf-fc987fbe-241e-55e3-90ba-68fa9974062c",
                        Extra   =>
                          Stabbypossum_Log.Field ("scope", "user")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("target", Target)
                          & Stabbypossum_Log.Field
                            ("embedded-result",
                             Stabbypossum_Groups.Federation
                               .Embedded_Group_Result'Image
                                 (Embedded_Result))
                          & Stabbypossum_Log.Field
                            ("fetch-status", Fetch_Status)
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "scope,uid,actor,target,embedded-result,"
                          & "fetch-status,activity-id,retry");
                  end if;
               end;
            end if;
         end;
      elsif Type_Name = "Update" then
         if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value then
            declare
               ID : constant String := String_Field (Object, "id");
            begin
               if Matches (Utype, "Person|Service|Application|Group") then
                  if Actor = To_String (Key_ID) then
                     if not Stabbypossum_Storage.Overwrite_Object
                       (Config, Actor, Object)
                       or else not Stabbypossum_Storage.Refresh_Following_Actor
                         (User, Actor, Object)
                     then
                        Deferred ("refresh-following-actor", "in-39");
                        return Transient_Error;
                     end if;

                     declare
                        Ignored : constant Boolean :=
                          Stabbypossum_Storage.Timeline_Touch (User);
                     begin
                        null;
                     end;
                  elsif not Stabbypossum_Storage.Enqueue_Actor_Refresh
                    (User, Actor, -10)
                  then
                     Deferred ("enqueue-actor-refresh", "in-40");
                     return Transient_Error;
                  else
                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.input",
                        Event   => "actor-refresh-enqueued",
                        Reason  => "update-key-mismatch",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 6275,
                        Site    => "xulf-748c5bf2-f285-56ad-af67-571d8a0887fd",
                        Extra   =>
                          Stabbypossum_Log.Field ("scope", "user")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("key-id", To_String (Key_ID))
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "scope,uid,actor,key-id,activity-id,retry");
                  end if;
               elsif Matches
                 (Utype, "Note|Page|Article|Video|Audio|Event|Question")
               then
                  if ID = "" then
                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.input",
                        Event   => "malformed",
                        Reason  => "update-missing-id",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 6285,
                        Site    => "xulf-7503ada5-de82-5563-8899-8d2877bd5819",
                        Extra   =>
                          Stabbypossum_Log.Field ("scope", "user")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("object-type", Utype)
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "scope,uid,actor,object-type,activity-id,retry");
                  else
                     declare
                        Atto : constant String := Attributed_To (Object);
                        Existing : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
                        Evidence : Stabbypossum_Delete_Evidence.Evidence_State;
                        Action : Stabbypossum_Delete_Evidence_Helpers.Upsert_Action;
                        Preserve_Local : Boolean := False;
                     begin
                        Stabbypossum_Delete_Evidence.Probe
                          (Config, ID, Existing, Evidence);
                        Preserve_Local :=
                          Stabbypossum_Delete_Evidence_Helpers.Preserve_Local_Canonical
                            (Evidence,
                             Starts_With
                               (Stabbypossum_Delete_Evidence.Owner_Of (Existing),
                                To_String (Config.Baseurl) & "/"));
                        Action := Stabbypossum_Delete_Evidence_Helpers.Decide_Upsert
                          (Evidence, Is_Create => False);
                        if Action = Stabbypossum_Delete_Evidence_Helpers.Retry_Upsert
                        then
                           Deferred ("delete-evidence-retry-upsert", "in-41");
                           return Transient_Error;
                        elsif Action =
                          Stabbypossum_Delete_Evidence_Helpers.Reject_Upsert
                        then
                           Stabbypossum_Log.Info_XULF
                             (Context => "queue.input",
                              Event   => "drop",
                              Reason  =>
                                (if Evidence =
                                   Stabbypossum_Delete_Evidence.Evidence_Deleted
                                 then "update-deleted-object"
                                 else "update-unknown-object"),
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 1,
                              Site    => "xulf-884288a8-bef3-589b-bb4d-a85ab939fbd2",
                              Extra   =>
                                Stabbypossum_Log.Field ("scope", "user")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field ("object-id", ID)
                                & Stabbypossum_Log.Field ("object-type", Utype)
                                & Stabbypossum_Log.Field
                                  ("activity-id", Activity_ID)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields =>
                                "scope,uid,actor,object-id,object-type,"
                                & "activity-id,retry");
                        elsif Atto = "" then
                           Stabbypossum_Log.Info_XULF
                             (Context => "queue.input",
                              Event   => "drop",
                              Reason  => "update-missing-attributed-to",
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 6296,
                              Site    => "xulf-7f341ab9-05e2-55b4-ace2-b0869f266b1d",
                              Extra   =>
                                Stabbypossum_Log.Field ("scope", "user")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field ("object-id", ID)
                                & Stabbypossum_Log.Field ("object-type", Utype)
                                & Stabbypossum_Log.Field
                                  ("activity-id", Activity_ID)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields =>
                                "scope,uid,actor,object-id,object-type,activity-id,retry");
                        elsif Atto /= To_String (Key_ID) then
                           if not Stabbypossum_Storage.Enqueue_Object_Request
                             (User, ID, -10)
                           then
                              Deferred ("enqueue-object-request", "in-42");
                              return Transient_Error;
                           end if;

                           Stabbypossum_Log.Debug_XULF
                             (Context => "queue.input",
                              Event   => "object-request-enqueued",
                              Reason  => "update-attributed-to-key-mismatch",
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 6306,
                              Site    => "xulf-5d0fffda-18cf-5e34-9b31-05efef301a08",
                              Extra   =>
                                Stabbypossum_Log.Field ("scope", "user")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field ("object-id", ID)
                                & Stabbypossum_Log.Field ("attributed-to", Atto)
                                & Stabbypossum_Log.Field
                                  ("key-id", To_String (Key_ID))
                                & Stabbypossum_Log.Field
                                  ("activity-id", Activity_ID)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields =>
                                "scope,uid,actor,object-id,attributed-to,key-id,activity-id,retry");
                        elsif Stabbypossum_Delete_Evidence.Owner_Of (Existing) /= Atto
                        then
                           Stabbypossum_Log.Info_XULF
                             (Context => "queue.input",
                              Event   => "drop",
                              Reason  => "update-stored-owner-mismatch",
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 1,
                              Site    => "xulf-3f126c56-25db-4c7d-91ac-438effae83ba",
                              Extra   =>
                                Stabbypossum_Log.Field ("activity-id", Activity_ID)
                                & Stabbypossum_Log.Field ("scope", "user")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field ("object-id", ID)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields =>
                                "scope,uid,actor,object-id,retry");
                        elsif Is_Local_URL (Config, ID)
                          and then not Is_Message_Mine (User, ID)
                        then
                           Stabbypossum_Log.Info_XULF
                             (Context => "queue.input",
                              Event   => "drop",
                              Reason  => "local-update-not-owned",
                              File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                              Line    => 6314,
                              Site    => "xulf-b027f4db-f379-552d-9848-7e15a4607008",
                              Extra   =>
                                Stabbypossum_Log.Field ("scope", "user")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field ("object-id", ID)
                                & Stabbypossum_Log.Field
                                  ("activity-id", Activity_ID)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields =>
                                "scope,uid,actor,object-id,activity-id,retry");
                        elsif not Preserve_Local
                          and then
                            (not Stabbypossum_Storage.Overwrite_Object
                               (Config, ID, Object)
                             or else not Publish_Content_Upsert (Object))
                        then
                           Deferred ("publish-content-upsert", "in-43");
                           return Transient_Error;
                        else
                           if Preserve_Local then
                              Stabbypossum_Log.Debug_XULF
                                (Context => "queue.input",
                                 Event => "canonical-preserved",
                                 Reason => "network-update-of-local-owner",
                                 File => "src/activitypub/stabbypossum_queue_inbound.adb",
                                 Line => 1,
                                 Site => "xulf-a237fc22-a2ae-42c7-a5ee-15842dcbd579",
                                 Extra => Stabbypossum_Log.Field ("uid", To_String (User.UID))
                                   & Stabbypossum_Log.Field ("actor", Actor)
                                   & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                                   & Stabbypossum_Log.Field ("activity-type", Type_Name)
                                   & Stabbypossum_Log.Field ("object-id", ID)
                                   & Stabbypossum_Log.Field ("object-type", Utype)
                                   & Stabbypossum_Log.Field
                                       ("stored-owner", Stabbypossum_Delete_Evidence.Owner_Of (Existing))
                                   & Stabbypossum_Log.Field ("timeline", "home")
                                   & Stabbypossum_Log.Field ("action", "preserve-local-canonical")
                                   & Stabbypossum_Log.Field ("retry", "false"),
                                 Required_Fields =>
                                   "uid,actor,activity-id,activity-type,object-id,"
                                   & "object-type,stored-owner,timeline,action,retry");
                           end if;
                           declare
                              Ignored : constant Boolean :=
                                Stabbypossum_Storage.Timeline_Touch (User);
                           begin
                              null;
                           end;

                           if Utype = "Question"
                             and then String_Field (Object, "closed") /= ""
                             and then
                               (Is_Message_Mine (User, ID)
                                or else Question_Voted_By_User
                                  (Config, User, ID))
                           then
                              Mark_Notify (Objid => ID);
                           end if;
                        end if;
                     end;
                  end if;
               else
                  if not Stabbypossum_Storage.Archive_Ignored
                    (Config, Message)
                  then
                     Stabbypossum_Log.Error_XULF
                       (Context => "queue.input",
                        Event   => "archive-failed",
                        Reason  => "unsupported-update-archive-failed",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 6913,
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "archive-ignored")
                          & Stabbypossum_Log.Field
                            ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("type", Type_Name)
                          & Stabbypossum_Log.Field
                            ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "true"));
                  end if;

                  Stabbypossum_Log.Info_XULF
                    (Context => "queue.input",
                     Event   => "drop",
                     Reason  => "unsupported-update-type",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 6365,
                     Site    => "xulf-0b1135e5-c317-5f64-8fbd-203056f9052d",
                     Extra   =>
                       Stabbypossum_Log.Field ("scope", "user")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("object-type", Utype)
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "scope,uid,actor,object-type,activity-id,retry");
               end if;
            end;
         end if;
      elsif Type_Name = "Delete" then
         declare
            Target : constant String := Object_ID (Object);
            Stored : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            Atto   : Unbounded_String := Null_Unbounded_String;
            Evidence : Stabbypossum_Delete_Evidence.Evidence_State;
            Action : Stabbypossum_Delete_Evidence_Helpers.Delete_Action;
         begin
            if Target /= "" then
               Stabbypossum_Delete_Evidence.Probe
                 (Config, Target, Stored, Evidence);
            else
               Evidence := Stabbypossum_Delete_Evidence.Evidence_Absent;
            end if;
            if Target = "" then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.input",
                  Event   => "malformed",
                  Reason  => "delete-missing-object",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 6261,
                  Site    => "xulf-038eaf62-16fc-4c4e-b439-55243b8d0a75",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,type,activity-id,retry");
            elsif Evidence = Stabbypossum_Delete_Evidence.Evidence_Lookup_Error
            then
               Deferred ("delete-evidence-lookup-error", "in-44");
               return Transient_Error;
            elsif Evidence /= Stabbypossum_Delete_Evidence.Evidence_Absent then
               Atto := To_Unbounded_String (Attributed_To (Stored));

               if Atto = Null_Unbounded_String then
                  Stabbypossum_Log.Info_XULF
                    (Context => "queue.input",
                     Event   => "drop",
                     Reason  => "delete-target-missing-attributed-to",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 6278,
                     Site    => "xulf-bc9fead2-89b1-428c-aaf8-fe1105e87172",
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("keyid", To_String (Key_ID))
                       & Stabbypossum_Log.Field ("object", Target)
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "uid,actor,keyid,object,activity-id,retry");
               elsif To_String (Atto) /= Actor
                 and then To_String (Atto) /= To_String (Key_ID)
               then
                  Stabbypossum_Log.Info_XULF
                    (Context => "queue.input",
                     Event   => "drop",
                     Reason  => "delete-attributed-to-mismatch",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 6294,
                     Site    => "xulf-ece44854-c2fe-4a91-88d8-578422d53392",
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("keyid", To_String (Key_ID))
                       & Stabbypossum_Log.Field ("attributed-to", To_String (Atto))
                       & Stabbypossum_Log.Field ("object", Target)
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "uid,actor,keyid,attributed-to,object,"
                       & "activity-id,retry");
               elsif Is_Local_URL (Config, Target)
                 and then not Is_Message_Mine (User, Target)
               then
                  Stabbypossum_Log.Info_XULF
                    (Context => "queue.input",
                     Event   => "drop",
                     Reason  => "delete-local-object-not-mine",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 6314,
                     Site    => "xulf-8def9652-6d04-4506-8024-e226a866d86a",
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("object", Target)
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "uid,actor,object,activity-id,retry");
               else
                  Action := Stabbypossum_Delete_Evidence_Helpers.Decide_Delete
                    (Evidence, Owner_Matches => True);
                  if Action = Stabbypossum_Delete_Evidence_Helpers.Retry_Delete
                  then
                     Deferred ("delete-evidence-retry-delete", "in-45");
                     return Transient_Error;
                  elsif Action =
                    Stabbypossum_Delete_Evidence_Helpers.Reject_Delete
                  then
                     null;
                  elsif Action = Stabbypossum_Delete_Evidence_Helpers
                    .Write_Delete_Evidence
                    and then not Stabbypossum_Delete_Evidence.Mark_Deleted
                      (Config       => Config,
                       ID           => Target,
                       Existing     => Stored,
                       Owner        => To_String (Atto),
                       Deleted_At   =>
                         (if String_Field (Message, "published") /= ""
                          then String_Field (Message, "published")
                          else ISO_UTC_Now),
                       Mutation_Key => Parent_Order_Key)
                  then
                     Stabbypossum_Log.Error_XULF
                       (Context => "queue.input",
                        Event   => "delete-not-applied",
                        Reason  => "tombstone-not-written",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 1,
                        Site    => "xulf-3e9a1c57-d2b4-4f86-a0e3-7c5b8d1f2a94",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("object", Target)
                          & Stabbypossum_Log.Field
                              ("stored-type", String_Field (Stored, "type"))
                          & Stabbypossum_Log.Field
                              ("stored-owner",
                               Stabbypossum_Delete_Evidence.Owner_Of (Stored))
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields =>
                          "uid,actor,object,stored-type,stored-owner,"
                          & "activity-id,retry");
                     return Transient_Error;
                  elsif not Publish_Home_Delete
                    (User, Target, For_New => True)
                    or else not Publish_Other_Home_Deletes (Target)
                    or else not Publish_Federated_Delete (Target)
                    or else not Publish_Notification_Deletes (Target)
                  then
                     Deferred ("publish-notification-deletes", "in-46");
                     return Transient_Error;
                  elsif Stabbypossum_JSON.Kind (Stored) = Stabbypossum_JSON.Object_Value
                    and then not Deliver_Counter
                      (In_Reply_To (Stored),
                       Stabbypossum_Local_Delivery_Helpers.Remove_Reply, Target)
                  then
                     Deferred ("deliver-counter", "in-47");
                     return Transient_Error;
                  end if;
               end if;
            else
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "delete-unknown-object",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 6334,
                  Site    => "xulf-84ae50e7-f544-49ad-b9a6-566a056e72ac",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("object", Target)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,object,activity-id,retry");
            end if;
         end;
      elsif Type_Name = "Ping"
      then
         declare
            ID : constant String := String_Field (Message, "id");
         begin
            if ID /= "" then
               if not Enqueue_Output_By_Actor
                 (Config, User, Actor, Msg_Pong (User, Actor, ID))
               then
                  Deferred ("enqueue-output-by-actor", "in-48");
                  return Transient_Error;
               end if;
            end if;
         end;
      elsif Type_Name = "Pong"
        or else Type_Name = "Block"
      then
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.input",
               Event   => "accepted",
               Reason  => (if Type_Name = "Block" then "block-type"
                           else "placeholder-type"),
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 6365,
               Site    => "xulf-4c8e7ea5-befb-4582-aa81-c5c3f7be2a52",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("type", Type_Name)
                 & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,actor,type,activity-id,retry");

            if Type_Name = "Block"
            then
               declare
                  package Rules renames Stabbypossum_Block_Rules;
                  use type Rules.Block_Form;
                  use type Rules.Block_Step;
                  Target : constant String := Object_ID (Object);
                  --  After the signature is checked, Key_ID is the owner
                  --  the key's document names (Verify_Signature).
                  --  Unsigned, there is no owner, and the form refuses it.
                  Key_Owner : constant String :=
                    (if Signature_Verified then To_String (Key_ID) else "");
                  Form : Rules.Block_Form;
                  Result : Integer := 0;

                  --  A refused form is the peer's doing: at WARN.
                  procedure Said
                    (Outcome : Rules.Record_Outcome; Reason : String)
                  is
                     use type Rules.Record_Outcome;
                     Extra : constant String :=
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field
                           ("key-owner",
                            (if Key_Owner = "" then "unsigned" else Key_Owner))
                       & Stabbypossum_Log.Field
                           ("object", (if Target = "" then "none" else Target))
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field
                           ("outcome", Rules.Record_Outcome'Image (Outcome))
                       & Stabbypossum_Log.Field ("retry", "false");
                     Required : constant String :=
                       "uid,actor,key-owner,object,activity-id,outcome,retry";
                  begin
                     if Outcome = Rules.Refused_Form then
                        Stabbypossum_Log.Warn_XULF
                          (Context => "queue.input",
                           Event   => "block",
                           Reason  => Reason,
                           File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                           Line    => 1,
                           Site    => "xulf-a2a09b29-4f45-4a42-af3d-26a73c942fc1",
                           Extra   => Extra,
                           Required_Fields => Required);
                     else
                        Stabbypossum_Log.Info_XULF
                          (Context => "queue.input",
                           Event   => "block",
                           Reason  => Reason,
                           File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                           Line    => 1,
                           Site    => "xulf-8098ae1c-33ed-45e9-85b7-9e30ebd544eb",
                           Extra   => Extra,
                           Required_Fields => Required);
                     end if;
                  end Said;
                  Community : constant String :=
                    Object_ID (Object_Field (Message, "target"));

                  function Known_Group (ID : String) return Boolean is
                     Stored : Stabbypossum_JSON.Value;
                  begin
                     return Stabbypossum_Storage.Get_Object (Config, ID, Stored)
                       and then String_Field (Stored, "type") = "Group";
                  end Known_Group;
                  Step : Rules.Block_Step;
               begin
                  --  The exact form first, before anything is written
                  --  (doc/block-rules.md, invariant 6); then a ban from a
                  --  community, which is not this moderator blocking the
                  --  reader: the community is left, and the moderator is
                  --  not recorded as having blocked anyone.
                  Form := Rules.Check_Block_Form
                    (Type_Name       => Type_Name,
                     Actor           => Actor,
                     Key_Owner       => Key_Owner,
                     Object_Is_Local =>
                       Target /= ""
                       and then (Target = To_String (User.Actor)
                                 or else Target = To_String (User.Actor_Alt)
                                 or else Stabbypossum_Webfinger_Aliases
                                   .Recipient_Is_User_Alias (User, Target)),
                     Id_Host         =>
                       Stabbypossum_Storage.Instance_Hostname (Activity_ID),
                     Actor_Host      =>
                       Stabbypossum_Storage.Instance_Hostname (Actor));
                  Step := Rules.Next_Step
                    (Form       => Form,
                     Has_Target => Community /= "",
                     --  A ban names its community (one followed, or a Group
                     --  known here: a ban told again after it was left)
                     --  and comes from the community itself; the form has
                     --  checked the actor signed it.  A moderator's ban
                     --  comes as the community's Announce.
                     Is_Ban  => Rules.Is_Community_Ban
                       (Has_Target      => Community /= "",
                        Known_Community =>
                          Community /= ""
                          and then (Stabbypossum_Storage.Is_Following
                                      (User, Community)
                                    or else Known_Group (Community)),
                        Actor           => Actor,
                        Community       => Community),
                     Already => Stabbypossum_Storage.Is_Blocked (User, Actor));

                  case Step is
                     when Rules.Refuse =>
                        --  A moderator's own copy of a ban, which Lemmy
                        --  always sends, is expected: INFO, not WARN.
                        if Form /= Rules.Form_Accepted then
                           Said (Rules.Refused_Form,
                                 Rules.Block_Form'Image (Form));
                        else
                           Said (Rules.Refused_Target,
                                 "target-not-a-community-ban");
                        end if;
                        --  A forged Block is told to the user, under the
                        --  name of who signed it and of whom it claimed.
                        if Rules.Notify_Attempt
                             (Step   => Step,
                              Form   => Form,
                              Signed => Key_Owner /= "")
                        then
                           Mark_Notify
                             (Event_Type  => "BlockAttempt",
                              Objid       => Actor,
                              Event_Actor => Key_Owner);
                           goto Block_Done;
                        end if;
                        return Processed;
                     when Rules.Keep =>
                        --  Nothing more from an account already on None,
                        --  a notification included: Blocks with a new id
                        --  each would otherwise notify without end.
                        Said (Rules.Already_Blocked, "already-blocked");
                        return Processed;
                     when Rules.Leave_Community | Rules.Record_Block =>
                        null;
                  end case;

                  if Step = Rules.Leave_Community then
                     --  The form has checked the object is this user, an
                     --  alias included.
                     if not Stabbypossum_Storage.Is_Following (User, Community)
                     then
                        Said (Rules.Left_Community, "community-not-followed");
                     elsif Leave_Banning_Community
                         (Community, To_String (User.Actor))
                       and then not Stabbypossum_Storage.Is_Following
                         (User, Community)
                     then
                        Said (Rules.Left_Community, "banned-from-community");
                        if not Config.Disable_Block_Notifications then
                           Mark_Notify;
                        end if;
                     else
                        --  A failed delete is logged at ERR by
                        --  Leave_Banning_Community; a follow gone meanwhile
                        --  is a race, said here, and tried again.
                        Stabbypossum_Log.Info_XULF
                          (Context => "queue.input",
                           Event   => "block",
                           Reason  => "community-leave-not-done",
                           File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                           Line    => 1,
                           Site    => "xulf-bb1d27a1-1ed8-499d-a27a-44bf06291f00",
                           Extra   =>
                             Stabbypossum_Log.Field ("uid", To_String (User.UID))
                             & Stabbypossum_Log.Field ("community", Community)
                             & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                             & Stabbypossum_Log.Field ("retry", "true"),
                           Required_Fields => "uid,community,activity-id,retry");
                        return Transient_Error;
                     end if;
                     goto Block_Done;
                  end if;

                  --  Decided before the block is recorded: recording it
                  --  mutes the actor, and a muted actor is not notified,
                  --  so asked afterwards the reader would never learn who
                  --  blocked them.  Only here and on a ban that left a
                  --  community: anything else would let Blocks with a new
                  --  id each notify without end.
                  if not Config.Disable_Block_Notifications then
                     Mark_Notify;
                  end if;

                  Result := Stabbypossum_Storage.Account_Block_Record
                    (Config,
                     User,
                     Actor,
                     Stabbypossum_Account_Block_Helpers.Remote_Block);
                  if Result /= 0 then
                     Stabbypossum_Log.Error_XULF
                       (Context => "queue.input",
                        Event   => "block-not-recorded",
                        Reason  => "account-block-record-failed",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 1,
                        Site    => "xulf-fef38d5e-14b8-4640-84a9-15cddb09ee3d",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("result", Result)
                          & Stabbypossum_Log.Field
                            ("outcome",
                             Rules.Record_Outcome'Image (Rules.Failed))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields =>
                          "uid,actor,activity-id,result,outcome,retry");
                     return Transient_Error;
                  end if;
                  Said (Rules.Recorded, "recorded");

                  --  They have ended the relationship, so it is over
                  --  here as well: leaving them in our following or
                  --  our followers would keep them in People and
                  --  keep delivering to someone who has said no.
                  --
                  --  Nothing is federated back: they already know,
                  --  their server dropped its side when it sent the
                  --  Block, and a delivery to someone who has just
                  --  blocked us earns a refusal we would then count
                  --  against them.
                  Stabbypossum_Queue.Sever_Follows
                    (Config, User, Actor, Tell_Remote => False);
                  <<Block_Done>>
               end;
            end if;
      elsif Type_Name = "Move" then
         declare
            Old_Account : constant String := Object_ID (Object);
            New_Account : constant String := String_Field (Message, "target");
            New_Actor   : Stabbypossum_JSON.Value;

            --  The new account adds the alias just before it moves, so a
            --  copy kept here is likely older than that: asked again.
            function Refetched return Boolean is
            begin
               return Stabbypossum_S2S_HTTP.ActivityPub_Request
                   (Config, User, New_Account, New_Actor) in 200 .. 299
                 and then Stabbypossum_JSON.Kind (New_Actor)
                   = Stabbypossum_JSON.Object_Value
                 and then Stabbypossum_Storage.Overwrite_Object
                   (Config, New_Account, New_Actor);
            end Refetched;
         begin
            if Old_Account = "" or else New_Account = "" then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.input",
                  Event   => "malformed",
                  Reason  => "move",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 6393,
                  Site    => "xulf-12c697d8-b70e-4be3-a204-d11fd5a8625c",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("old-account", Old_Account)
                    & Stabbypossum_Log.Field ("new-account", New_Account)
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "uid,actor,old-account,new-account,activity-id,retry");
               if not Stabbypossum_Storage.Archive_Ignored
                 (Config, Message)
               then
                  Stabbypossum_Log.Error_XULF
                    (Context => "queue.input",
                     Event   => "archive-failed",
                     Reason  => "malformed-move-archive-failed",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 6841,
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "archive-ignored")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("old-account", Old_Account)
                       & Stabbypossum_Log.Field ("new-account", New_Account)
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field ("retry", "true"));
               end if;
            elsif Old_Account /= To_String (Key_ID) then
               Stabbypossum_Log.Info_XULF
                 (Context => "queue.input",
                  Event   => "drop",
                  Reason  => "move-key-mismatch",
                  File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                  Line    => 6542,
                  Site    => "xulf-be28b8c0-c657-571f-9f5e-813c4bedc117",
                  Extra   =>
                    Stabbypossum_Log.Field ("scope", "user")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("old-account", Old_Account)
                    & Stabbypossum_Log.Field ("key-id", To_String (Key_ID))
                    & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "scope,uid,actor,old-account,key-id,activity-id,retry");
               if not Stabbypossum_Storage.Archive_Ignored
                 (Config, Message)
               then
                  Stabbypossum_Log.Error_XULF
                    (Context => "queue.input",
                     Event   => "archive-failed",
                     Reason  => "move-key-mismatch-archive-failed",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 7124,
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "archive-ignored")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("old-account", Old_Account)
                       & Stabbypossum_Log.Field
                         ("key-id", To_String (Key_ID))
                       & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                       & Stabbypossum_Log.Field ("retry", "true"));
               end if;
            else
               --  Only a semantically valid, signer-owned Move may notify.
               Mark_Notify;
               if Stabbypossum_Storage.Is_Following (User, Old_Account) then
                  if not (Stabbypossum_Storage.Get_Object
                            (Config, New_Account, New_Actor)
                          and then Value_Contains
                            (Object_Field (New_Actor, "alsoKnownAs"),
                             Old_Account))
                    and then not Refetched
                  then
                     Stabbypossum_Log.Info_XULF
                       (Context => "queue.input",
                        Event   => "defer",
                        Reason  => "move-new-actor-missing",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 6557,
                        Site    => "xulf-0551e38b-4d84-58a7-993e-579707dccb36",
                        Extra   =>
                          Stabbypossum_Log.Field ("scope", "user")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("old-account", Old_Account)
                          & Stabbypossum_Log.Field ("new-account", New_Account)
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields =>
                          "scope,uid,actor,old-account,new-account,activity-id,retry");
                     return Transient_Error;
                  end if;

                  if not Value_Contains
                    (Object_Field (New_Actor, "alsoKnownAs"), Old_Account)
                  then
                     Stabbypossum_Log.Info_XULF
                       (Context => "queue.input",
                        Event   => "drop",
                        Reason  => "move-missing-alsoknownas",
                        File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                        Line    => 6566,
                        Site    => "xulf-9e6f4eb8-5f3b-5b47-8ac8-9a4fc0bfee2e",
                        Extra   =>
                          Stabbypossum_Log.Field ("scope", "user")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("old-account", Old_Account)
                          & Stabbypossum_Log.Field ("new-account", New_Account)
                          & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "scope,uid,actor,old-account,new-account,activity-id,retry");
                  else
                     declare
                        Follow : constant Stabbypossum_JSON.Value :=
                          Msg_Follow (Config, User, New_Account);
                        New_ID : constant String := Object_ID
                          (Object_Field (Follow, "object"));
                        Old_Follow : Stabbypossum_JSON.Value;
                     begin
                        if Stabbypossum_JSON.Kind (Follow) = Stabbypossum_JSON.Object_Value
                          and then New_ID /= ""
                        then
                           if not Stabbypossum_Storage.Add_Following
                             (Config, User, New_ID, Follow)
                             or else not Enqueue_Output_By_Actor
                               (Config, User, New_ID, Follow)
                           then
                              Deferred ("enqueue-output-by-actor", "in-49");
                              return Transient_Error;
                           end if;
                        end if;

                        if Stabbypossum_Storage.Get_Following
                          (User, Old_Account, Old_Follow)
                        then
                           declare
                              Undo : constant Stabbypossum_JSON.Value :=
                                Msg_Undo
                                  (User, Object_Field (Old_Follow, "object"));
                           begin
                              if not Stabbypossum_Storage.Delete_Following
                                (User, Old_Account)
                                or else not Enqueue_Output_By_Actor
                                  (Config, User, Old_Account, Undo)
                              then
                                 Deferred ("enqueue-output-by-actor", "in-50");
                                 return Transient_Error;
                              end if;
                           end;
                        end if;
                     end;
                  end if;
               end if;
            end if;
         end;
      elsif Type_Name = "Flag" then
         --  A report is another instance telling us it disapproves.  It
         --  carries no authority here and triggers nothing; it used to
         --  be relayed to the administrator as a message, an
         --  interruption whose only available answer was to read it.
         --
         --  It goes to the end instead: held where it can be found for
         --  the week the terminal state keeps things, then swept with
         --  everything else that stopped there.  Nobody is woken, and
         --  nothing is destroyed in the moment it arrives.
         Stabbypossum_Log.Info_XULF
           (Context => "queue.input",
            Event   => "flag-terminated",
            Reason  => "remote-report-not-actionable-here",
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 2951,
            Site    => "xulf-7b3e19d5-4c02-4a86-91ef-3d5c8a2b6047",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "actor,activity-id,retry");
         return Fatal_Error;
      else
         if not Stabbypossum_Storage.Archive_Ignored (Config, Message) then
            Stabbypossum_Log.Error_XULF
              (Context => "queue.input",
               Event   => "archive-failed",
               Reason  => "unsupported-type-archive-failed",
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 6942,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "archive-ignored")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("type", Type_Name)
                 & Stabbypossum_Log.Field ("activity-id", Activity_ID)
                 & Stabbypossum_Log.Field ("retry", "true"));
         end if;

         Stabbypossum_Log.Info_XULF
           (Context => "queue.input",
            Event   => "drop",
            Reason  => "unsupported-type",
            File    => "src/activitypub/stabbypossum_queue_inbound.adb",
            Line    => 6504,
            Site    => "xulf-42ef05bc-6e81-488b-9819-5e37acc5fef2",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("type", Type_Name)
              & Stabbypossum_Log.Field ("activity-id", Activity_ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,actor,type,activity-id,retry");
      end if;

      if Do_Notify then
         if Type_Name = "Create"
           and then Boolean_Field (User_Config (User), "auto_boost")
         then
            declare
               Boost : constant Stabbypossum_JSON.Value :=
                 Msg_Announce (Config, User, To_String (Notify_Objid));
            begin
               if Stabbypossum_JSON.Kind (Boost) /= Stabbypossum_JSON.Null_Value then
                  if not Stabbypossum_Storage.Enqueue_Message (User, Boost) then
                     Deferred ("enqueue-message", "in-51");
                     return Transient_Error;
                  end if;

                  Stabbypossum_Log.Debug_XULF
                    (Context => "queue.input",
                     Event   => "auto-boost",
                     Reason  => "notification-auto-boost",
                     File    => "src/activitypub/stabbypossum_queue_inbound.adb",
                     Line    => 6532,
                     Site    => "xulf-efd09be9-b06c-4bb3-8cfc-45fb3339b86c",
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", Actor)
                       & Stabbypossum_Log.Field ("object-id", To_String (Notify_Objid))
                       & Stabbypossum_Log.Field ("type", Type_Name)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "uid,actor,object-id,type,retry");
               end if;
            end;
         end if;

         if not Publish_Notification then
            Stabbypossum_Log.Error_XULF
              (Context => "queue.input",
               Event   => "notification-failed",
               Reason  => "publish-failed",
               File    => "src/activitypub/stabbypossum_queue_inbound.adb",
               Line    => 1,
               Site    => "xulf-8520ff0f-c15b-453b-98d1-7a0ca4bd47dd",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("type", To_String (Notify_Type))
                 & Stabbypossum_Log.Field ("actor", To_String (Notify_Actor))
                 & Stabbypossum_Log.Field ("object-id", To_String (Notify_Objid))
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "uid,type,actor,object-id,retry");
            return Transient_Error;
         end if;
      end if;

      return Processed;
   end Process_Input_Message;
