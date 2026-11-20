with Stabbypossum_Legacy_Fields;
with Stabbypossum_JSON;
with Stabbypossum_Counter_Delivery;
with Stabbypossum_Delivery_Receipts;
with Stabbypossum_Fetch_Pool;
with Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Gate;
with Stabbypossum_Spool_IO.V2;
separate (Stabbypossum_Queue)
   function Process_User_Message
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value;
      Parent_Job_ID : String;
      Parent_Order_Key : String;
      Trusted_Internal_Evidence : Boolean) return Boolean
   is
      use Stabbypossum_JSON;
      use type Stabbypossum_Local_Delivery_Emission_Helpers.Boost_Mutation_Action;
      Inboxes : String_Vectors.Vector;
      --  The inboxes a public post reaches only because they are in the
      --  list of known shared inboxes: no one there was addressed.
      Broadcast_Only : String_Vectors.Vector;
      --  The recipients with a row of the user's on them, each sent its
      --  own copy at its own inbox, so the spool holds and counts it for
      --  that account alone.
      Own_Actors, Own_Inboxes : String_Vectors.Vector;
      Type_Name : constant String := String_Field (Message, "type");
      Single_Attempt : constant Boolean :=
        Boolean_Field (Message, "instance_single_attempt")
        or else Boolean_Field
          (Message, Stabbypossum_Legacy_Fields.Legacy ("instance_single_attempt"));
      Message_To_Send : Stabbypossum_JSON.Value :=
        Copy_JSON (Message);
      Recipients : constant String_Vectors.Vector :=
        Recipient_List (User, Message, True);

      function Resolve_Entry_Key
        (Target   : Stabbypossum_Local_Delivery.Delivery_Target;
         ID       : String;
         For_New  : Boolean;
         Key      : out Unbounded_String) return Boolean
      is
         Lookup : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
         Reservation : Stabbypossum_Local_Delivery.Entry_Key_Reservation_Status;
         Records : Natural := 0;
         Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;

         procedure Report (Failure : Boolean; Event, Reason, Detail : String) is
            Extra : constant String :=
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
              & Stabbypossum_Log.Field ("entry-id", ID)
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
                 (Context => "local-delivery.publisher",
                  Event   => Event,
                  Reason  => Reason,
                  File    => "src/activitypub/stabbypossum_queue_messages.adb",
                  Line    => 1,
                  Site    => "xulf-4d7a9c2e-1b6f-4e83-a2c5-9e0b7f3d6a58",
                  Extra   => Extra,
                  Required_Fields => Required);
            else
               Stabbypossum_Log.Info_XULF
                 (Context => "local-delivery.publisher",
                  Event   => Event,
                  Reason  => Reason,
                  File    => "src/activitypub/stabbypossum_queue_messages.adb",
                  Line    => 1,
                  Site    => "xulf-0a5c8e13-6d2b-4f97-8b41-c3e9d7a2f605",
                  Extra   => Extra,
                  Required_Fields => Required);
            end if;
         end Report;
      begin
         Key := Null_Unbounded_String;
         Stabbypossum_Local_Delivery.Find_Entry_Key
           (Target, ID, ID, Key, Lookup);
         if Lookup =
           Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered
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
              (Target, ID, ID, Key, Lookup);
         end if;

         if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Found then
            return True;
         elsif Lookup = Stabbypossum_Local_Delivery.Entry_Key_Not_Found then
            if For_New then
               Stabbypossum_Local_Delivery.Reserve_Entry_Key
                 (Target        => Target,
                  Entry_ID      => ID,
                  Object_ID     => ID,
                  Suggested_Key => Parent_Order_Key,
                  Entry_Key     => Key,
                  Status        => Reservation);
               if Reservation not in
                 Stabbypossum_Local_Delivery.Entry_Key_Reserved
                 | Stabbypossum_Local_Delivery.Entry_Key_Reservation_Reused
               then
                  Report
                    (True, "resolve-entry-key-failed",
                     "entry-key-reservation-rejected",
                     Stabbypossum_Local_Delivery.Entry_Key_Reservation_Status'Image
                       (Reservation));
                  return False;
               end if;
            end if;
            return True;
         else
            Report
              (True, "resolve-entry-key-failed", "entry-key-lookup-failed",
               Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status'Image (Lookup));
            return False;
         end if;
      end Resolve_Entry_Key;

      function Publish_Authored_Mutation return Boolean is
         Activity : constant String := String_Field (Message, "type");
         Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
         ID : constant String := Object_ID (Object);
         Is_Delete : constant Boolean := Activity = "Delete";
         Is_Status : constant Boolean :=
           Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
           and then Matches
             (Object_Type (Object),
              "Note|Article|Question|Audio|Video|Event");
         Owned : constant Boolean :=
           (if Is_Delete
            then Is_Message_Mine (User, ID)
            else Attributed_To (Object) = To_String (User.Actor));
         Target : constant Stabbypossum_Local_Delivery.Delivery_Target :=
           Stabbypossum_Local_Delivery.User_Target
             (User, Stabbypossum_Local_Delivery.Authored_Timeline);
         Entry_Key : Unbounded_String;
         Action : constant
           Stabbypossum_Local_Delivery_Emission_Helpers.Authored_Mutation_Action :=
             Stabbypossum_Local_Delivery_Emission_Helpers.Decide_Authored
               (Activity_Is_Create_Or_Update =>
                  Activity in "Create" | "Update",
                Activity_Is_Delete           => Is_Delete,
                Object_Is_Status             => Is_Status,
                Object_Is_Owned              => Owned,
                --  Public-in-cc is the unlisted state.  Authored is the
                --  public account-status view, so only Public in `to`
                --  qualifies.
                Object_Is_Public             => Is_Public_To (Object),
                Has_Object_ID                => ID /= "");
      begin
         --  Authored is the public account-status view. Non-status activities
         --  and non-public local content must not enter it.
         if Action =
           Stabbypossum_Local_Delivery_Emission_Helpers.Skip_Authored
         then
            return True;
         end if;

         if not Resolve_Entry_Key
           (Target,
            ID,
            --  A Delete is also a first-class negative mutation.  If it
            --  reaches this FIFO before an older authored upsert child, its
            --  durable journal identity must still exist so that the delayed
            --  child is acknowledged as stale instead of resurrecting the
            --  public account-status view.
            For_New => True,
            Key => Entry_Key)
         then
            return False;
         end if;

         if Action =
           Stabbypossum_Local_Delivery_Emission_Helpers.Delete_Authored
         then
            declare
               Empty_Projection : constant Stabbypossum_JSON.Value := Create_Object;
            begin
               return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
                 (Base            => To_String (Config.Basedir),
                  UID             => To_String (User.UID),
                  Parent_Job_ID   => Parent_Job_ID,
                  Timeline        =>
                    Stabbypossum_Local_Delivery.Authored_Timeline,
                  Operation       => Stabbypossum_Local_Delivery.Delete_Operation,
                  Entry_Key       => To_String (Entry_Key),
                  Mutation_Key    => Parent_Order_Key,
                  Entry_ID        => ID,
                  Object_ID       => ID,
                  Revision        => "",
                  Projection_Type =>
                    Stabbypossum_Local_Delivery.Status_Projection,
                  Projection      => Empty_Projection);
            end;
         else
            declare
               Projection : constant Stabbypossum_JSON.Value :=
                 Stabbypossum_Status_Projection.Build_Local
                   (Config, User, Object);
            begin
               if Stabbypossum_JSON.Kind (Projection) /= Stabbypossum_JSON.Object_Value then
                  return False;
               end if;
               return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
                 (Base            => To_String (Config.Basedir),
                  UID             => To_String (User.UID),
                  Parent_Job_ID   => Parent_Job_ID,
                  Timeline        =>
                    Stabbypossum_Local_Delivery.Authored_Timeline,
                  Operation       => Stabbypossum_Local_Delivery.Upsert_Operation,
                  Entry_Key       => To_String (Entry_Key),
                  Mutation_Key    => Parent_Order_Key,
                  Entry_ID        => ID,
                  Object_ID       => ID,
                  Revision        =>
                    Stabbypossum_Status_Projection.Revision (Projection),
                  Projection_Type =>
                    Stabbypossum_Local_Delivery.Status_Projection,
                  Projection      => Projection);
            end;
         end if;
      end Publish_Authored_Mutation;

      function Local_UID (Actor : String) return String;

      function Publish_Delete_Tombstone
        (Target_UID : String;
         Timeline   : Stabbypossum_Local_Delivery.Timeline_Kind;
         Target     : Stabbypossum_Local_Delivery.Delivery_Target;
         ID         : String) return Boolean;

      function Publish_Local_Status_Upserts return Boolean is
         Activity : constant String := String_Field (Message, "type");
         Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
         ID : constant String := Object_ID (Object);
         Embedded_Announce : constant Stabbypossum_JSON.Value :=
           (if Activity = "Undo" and then Object_Type (Object) = "Announce"
            then Object else Stabbypossum_JSON.Create_Null);
         Boost_Activity_ID : constant String :=
           (if Activity = "Announce" then Object_ID (Message)
            elsif Stabbypossum_JSON.Kind (Embedded_Announce) = Stabbypossum_JSON.Object_Value
            then Object_ID (Embedded_Announce)
            else "");
         Boost_Target_ID : constant String :=
           (if Activity = "Announce" then ID
            elsif Stabbypossum_JSON.Kind (Embedded_Announce) = Stabbypossum_JSON.Object_Value
            then Object_ID (Object_Field (Embedded_Announce, "object"))
            else "");
         Boost_Owned : constant Boolean :=
           (if Activity = "Announce"
            then String_Field (Message, "actor") = To_String (User.Actor)
            elsif Stabbypossum_JSON.Kind (Embedded_Announce) = Stabbypossum_JSON.Object_Value
            then String_Field (Embedded_Announce, "actor") =
              To_String (User.Actor)
            else False);
         Boost_Public : constant Boolean :=
           (if Activity = "Announce" then Is_Public (Message)
            elsif Stabbypossum_JSON.Kind (Embedded_Announce) = Stabbypossum_JSON.Object_Value
            then Is_Public (Embedded_Announce)
            else False);
         Target_Object : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
         Target_Evidence : Stabbypossum_Delete_Evidence.Evidence_State :=
           Stabbypossum_Delete_Evidence.Evidence_Absent;
         Target_Is_Status : Boolean := False;
         Boost_Action :
           Stabbypossum_Local_Delivery_Emission_Helpers.Boost_Mutation_Action :=
             Stabbypossum_Local_Delivery_Emission_Helpers.Skip_Boost;
         Is_Status : constant Boolean :=
           Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
           and then Matches
             (Object_Type (Object),
              "Note|Article|Question|Audio|Video|Event");
         Is_Owned : constant Boolean :=
           Attributed_To (Object) = To_String (User.Actor);
         Projection : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
         Account_Is_Private : constant Boolean :=
           Boolean_Field (User_Config (User), "private");
         Community : constant String :=
           (if Is_Status and then Is_Owned
            then Stabbypossum_Groups.Federation.Community_Of
              (Stabbypossum_Group_Port.For_Reader (Config, User), Object)
            else "");

         function Publish_One
           (Target_UID  : String;
            Timeline    : Stabbypossum_Local_Delivery.Timeline_Kind;
            Target      : Stabbypossum_Local_Delivery.Delivery_Target;
            Entry_ID    : String := ID;
            Stored_ID   : String := ID)
            return Boolean
         is
            Entry_Key : Unbounded_String;
         begin
            if not Resolve_Entry_Key (Target, Entry_ID, True, Entry_Key) then
               return False;
            end if;
            return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
              (Base            => To_String (Config.Basedir),
               UID             => Target_UID,
               Parent_Job_ID   => Parent_Job_ID,
               Timeline        => Timeline,
               Operation       => Stabbypossum_Local_Delivery.Upsert_Operation,
               Entry_Key       => To_String (Entry_Key),
               Mutation_Key    => Parent_Order_Key,
               Entry_ID        => Entry_ID,
               Object_ID       => Stored_ID,
               Revision        =>
                 Stabbypossum_Status_Projection.Revision (Projection),
               Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
               Projection      => Projection);
         end Publish_One;

         Target_User : Stabbypossum_Storage.User;
      begin
         --  A boost is a projection of a canonical status, not an ownership
         --  claim over the target.  Consult durable delete evidence before
         --  reading it so delayed/replayed Announce work cannot resurrect a
         --  target which has already been deleted.
         if Activity = "Announce"
           and then Boost_Owned
           and then Boost_Public
           and then Boost_Activity_ID /= ""
           and then Boost_Target_ID /= ""
         then
            Stabbypossum_Delete_Evidence.Probe
              (Config, Boost_Target_ID, Target_Object, Target_Evidence);
            Target_Is_Status :=
              Target_Evidence = Stabbypossum_Delete_Evidence.Evidence_Live
              and then Stabbypossum_JSON.Kind (Target_Object) = Stabbypossum_JSON.Object_Value
              and then Matches
                (Object_Type (Target_Object),
                 "Note|Article|Question|Audio|Video|Event");
         end if;

         Boost_Action :=
           Stabbypossum_Local_Delivery_Emission_Helpers.Decide_Boost
             (Activity_Is_Announce => Activity = "Announce",
              Activity_Is_Undo     => Activity = "Undo",
              Object_Is_Announce   =>
                Stabbypossum_JSON.Kind (Embedded_Announce) = Stabbypossum_JSON.Object_Value,
              Activity_Is_Owned    => Boost_Owned,
              Activity_Is_Public   => Boost_Public,
              Has_Activity_ID      => Boost_Activity_ID /= "",
              Has_Target_ID        => Boost_Target_ID /= "",
              Target_Evidence      => Target_Evidence,
              Target_Is_Status     => Target_Is_Status);

         if Boost_Action =
           Stabbypossum_Local_Delivery_Emission_Helpers.Retry_Boost
         then
            return False;
         end if;

         if Boost_Action =
           Stabbypossum_Local_Delivery_Emission_Helpers.Delete_Boost
         then
            return Publish_Delete_Tombstone
              (To_String (User.UID),
               Stabbypossum_Local_Delivery.Home_Timeline,
               Stabbypossum_Local_Delivery.User_Target
                 (User, Stabbypossum_Local_Delivery.Home_Timeline),
               Boost_Activity_ID)
              and then Publish_Delete_Tombstone
                ("", Stabbypossum_Local_Delivery.Federated_Timeline,
                 Stabbypossum_Local_Delivery.Federated_Target (Config),
                 Boost_Activity_ID);
         elsif Boost_Action =
           Stabbypossum_Local_Delivery_Emission_Helpers.Upsert_Boost
         then
            Projection := Stabbypossum_Status_Projection.Build_Local_Reblog
              (Config, User, Message, Target_Object);
            if Stabbypossum_JSON.Kind (Projection) /= Stabbypossum_JSON.Object_Value then
               return False;
            end if;
            return Publish_One
              (To_String (User.UID),
               Stabbypossum_Local_Delivery.Home_Timeline,
               Stabbypossum_Local_Delivery.User_Target
                 (User, Stabbypossum_Local_Delivery.Home_Timeline),
               Boost_Activity_ID,
               Boost_Activity_ID)
              and then Publish_One
                ("", Stabbypossum_Local_Delivery.Federated_Timeline,
                 Stabbypossum_Local_Delivery.Federated_Target (Config),
                 Boost_Activity_ID,
                 Boost_Activity_ID);
         end if;

         if Activity not in "Create" | "Update"
           or else not Is_Status or else not Is_Owned or else ID = ""
         then
            return True;
         end if;
         Projection := Stabbypossum_Status_Projection.Build_Local
           (Config, User, Object);
         if Stabbypossum_JSON.Kind (Projection) /= Stabbypossum_JSON.Object_Value then
            return False;
         end if;

         --  A message in a community is the community's, not Home's, as the
         --  same message from anyone else is: its thread holds it, and the
         --  community's Announce brings a new post to the groups timeline.
         if Community /= "" then
            Stabbypossum_Log.Debug_XULF
              (Context => "group.timeline",
               Event   => "own-not-home",
               Reason  => "message-in-community",
               File    => "src/activitypub/stabbypossum_queue_messages.adb",
               Line    => 1,
               Site    => "xulf-2d7a9e14-6c38-4b5f-a0e1-8f3c5b7d2a96",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("community", Community)
                 & Stabbypossum_Log.Field ("object-id", ID)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,community,object-id,retry");
         elsif not Publish_One
           (To_String (User.UID),
            Stabbypossum_Local_Delivery.Home_Timeline,
            Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Home_Timeline))
         then
            return False;
         end if;
         if Stabbypossum_Local_Delivery_Emission_Helpers
           .Should_Publish_Federated_Status
             (Object_Is_Public   => Is_Public_To (Object),
              Account_Is_Private => Account_Is_Private)
           and then not Publish_One
             ("", Stabbypossum_Local_Delivery.Federated_Timeline,
              Stabbypossum_Local_Delivery.Federated_Target (Config))
         then
            return False;
         end if;

         for Recipient of Recipients loop
            declare
               UID : constant String := Local_UID (Recipient);
            begin
               if Community = ""
                 and then UID /= "" and then UID /= To_String (User.UID)
                 and then Stabbypossum_Storage.Open_User
                   (Config, UID, Target_User)
                 and then not Publish_One
                   (UID, Stabbypossum_Local_Delivery.Home_Timeline,
                    Stabbypossum_Local_Delivery.User_Target
                      (Target_User, Stabbypossum_Local_Delivery.Home_Timeline))
               then
                  return False;
               end if;
            end;
         end loop;
         return True;
      end Publish_Local_Status_Upserts;

      function Publish_Delete_Tombstone
        (Target_UID : String;
         Timeline   : Stabbypossum_Local_Delivery.Timeline_Kind;
         Target     : Stabbypossum_Local_Delivery.Delivery_Target;
         ID         : String) return Boolean
      is
         Entry_Key : Unbounded_String;
         Empty_Projection : constant Stabbypossum_JSON.Value := Create_Object;
      begin
         if not Resolve_Entry_Key
           (Target, ID, For_New => True, Key => Entry_Key)
         then
            return False;
         end if;
         return Stabbypossum_Queue_Publisher.Publish_Local_Delivery
           (Base            => To_String (Config.Basedir),
            UID             => Target_UID,
            Parent_Job_ID   => Parent_Job_ID,
            Timeline        => Timeline,
            Operation       => Stabbypossum_Local_Delivery.Delete_Operation,
            Entry_Key       => To_String (Entry_Key),
            Mutation_Key    => Parent_Order_Key,
            Entry_ID        => ID,
            Object_ID       => ID,
            Revision        => "",
            Projection_Type => Stabbypossum_Local_Delivery.Status_Projection,
            Projection      => Empty_Projection);
      end Publish_Delete_Tombstone;

      function Local_UID (Actor : String) return String is
         Prefix : constant String := To_String (Config.Baseurl) & "/";
         Rest : constant String :=
           (if Actor'Length > Prefix'Length
              and then Actor (Actor'First .. Actor'First + Prefix'Length - 1)
                = Prefix
            then Actor (Actor'First + Prefix'Length .. Actor'Last)
            else "");
      begin
         if Rest = "" or else Ada.Strings.Fixed.Index (Rest, "/") /= 0 then
            return "";
         end if;
         return Rest;
      exception
         when others =>
            return "";
      end Local_UID;

      function Publish_Remaining_Delete_Tombstones return Boolean is
         Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
         ID : constant String := Object_ID (Object);
         Target_User : Stabbypossum_Storage.User;
      begin
         if Type_Name /= "Delete" or else ID = "" then
            return True;
         end if;

         --  The author's own home, the public federated view and the groups
         --  timeline (a community relays the author's post back) can each
         --  contain the same canonical status under independent stable keys.
         if not Publish_Delete_Tombstone
           (To_String (User.UID), Stabbypossum_Local_Delivery.Home_Timeline,
            Stabbypossum_Local_Delivery.User_Target
              (User, Stabbypossum_Local_Delivery.Home_Timeline), ID)
           or else not Publish_Delete_Tombstone
             ("", Stabbypossum_Local_Delivery.Federated_Timeline,
              Stabbypossum_Local_Delivery.Federated_Target (Config), ID)
           or else not Publish_Delete_Tombstone
             (To_String (User.UID), Stabbypossum_Local_Delivery.Groups_Timeline,
              Stabbypossum_Local_Delivery.User_Target
                (User, Stabbypossum_Local_Delivery.Groups_Timeline), ID)
         then
            return False;
         end if;

         --  Replace the historical local shared-inbox round trip with direct
         --  semantic tombstones for every local recipient occurrence.
         for Actor of Recipients loop
            declare
               UID : constant String := Local_UID (Actor);
            begin
               if UID /= ""
                 and then UID /= To_String (User.UID)
                 and then Stabbypossum_Storage.Open_User (Config, UID, Target_User)
                 and then not Publish_Delete_Tombstone
                   (UID, Stabbypossum_Local_Delivery.Home_Timeline,
                    Stabbypossum_Local_Delivery.User_Target
                      (Target_User, Stabbypossum_Local_Delivery.Home_Timeline), ID)
               then
                  return False;
               end if;
            end;
         end loop;
         return True;
      end Publish_Remaining_Delete_Tombstones;

      --  The local user's own action, delivered as a counter delta to every
      --  timeline holding the target (the object of a Like/Announce/Undo,
      --  the parent of a reply, the parent of a deleted reply).
      function Publish_Counter_Deltas return Boolean is
         Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
         Handle : constant String :=
           Stabbypossum_Counter_Delivery.Local_Handle
             (Config, To_String (User.UID));

         function Deliver
           (Object_ID : String;
            Kind      : Stabbypossum_Counter_Delivery.Counter_Delta_Kind;
            Member    : String) return Boolean
         is
         begin
            return Object_ID = ""
              or else Member = ""
              or else Stabbypossum_Counter_Delivery.Publish
                (Config, Parent_Job_ID, Parent_Order_Key,
                 Object_ID, Kind, Member);
         end Deliver;
      begin
         if Type_Name = "Like" then
            return Deliver
              (Object_ID (Object),
               Stabbypossum_Local_Delivery_Helpers.Add_Star, Handle);
         elsif Type_Name = "Dislike" then
            return Deliver
              (Object_ID (Object),
               Stabbypossum_Local_Delivery_Helpers.Add_Dislike, Handle);
         elsif Type_Name = "Announce" then
            return Deliver
              (Object_ID (Object),
               Stabbypossum_Local_Delivery_Helpers.Add_Reblog, Handle);
         elsif Type_Name = "Undo" then
            if Object_Type (Object) = "Like" then
               return Deliver
                 (Object_Target (Object),
                  Stabbypossum_Local_Delivery_Helpers.Remove_Star, Handle);
            elsif Object_Type (Object) = "Dislike" then
               return Deliver
                 (Object_Target (Object),
                  Stabbypossum_Local_Delivery_Helpers.Remove_Dislike, Handle);
            elsif Object_Type (Object) = "Announce" then
               return Deliver
                 (Object_Target (Object),
                  Stabbypossum_Local_Delivery_Helpers.Remove_Reblog, Handle);
            end if;
            return True;
         elsif Type_Name = "Create" then
            return Deliver
              (In_Reply_To (Object),
               Stabbypossum_Local_Delivery_Helpers.Add_Reply, Object_ID (Object));
         elsif Type_Name = "Delete" then
            declare
               ID     : constant String := Object_ID (Object);
               Stored : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
            begin
               if ID = ""
                 or else not Stabbypossum_Storage.Get_Object (Config, ID, Stored)
               then
                  return True;
               end if;
               return Deliver
                 (In_Reply_To (Stored),
                  Stabbypossum_Local_Delivery_Helpers.Remove_Reply, ID);
            end;
         end if;
         return True;
      end Publish_Counter_Deltas;

      function Cleanup_Deleted_Status return Boolean is
         Object : constant Stabbypossum_JSON.Value := Object_Field (Message, "object");
         ID : constant String := Object_ID (Object);
      begin
         if Type_Name /= "Delete" or else ID = "" then
            return True;
         end if;
         return Stabbypossum_Storage.Delete_Draft_Object (User, ID)
           and then Stabbypossum_Storage.Delete_Scheduled_Object (User, ID)
           and then Stabbypossum_Storage.Delete_Object (Config, ID);
      end Cleanup_Deleted_Status;

      procedure Enqueue_Inbox (Inbox : String) is
      begin
         if Inbox = "" then
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.fanout",
               Event   => "inbox-skipped",
               Reason  => "empty-inbox",
               File    => "src/activitypub/stabbypossum_queue_messages.adb",
               Line    => 5415,
               Site    => "xulf-c7792e0d-cd12-455c-9c8c-5b2dc6d3ed65",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "skip-inbox")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                 & Stabbypossum_Log.Field ("activity-type", Type_Name)
                 & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
                 & Stabbypossum_Log.Field ("inbox", "n/a")
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uid,actor,activity-type,activity-id,inbox,retry");
         else
            declare
               Before : constant Natural := Natural (Inboxes.Length);
            begin
               Add_Unique (Inboxes, Inbox);
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.fanout",
                  Event   =>
                    (if Natural (Inboxes.Length) = Before
                     then "inbox-deduplicated" else "inbox-added"),
                  Reason  =>
                    (if Natural (Inboxes.Length) = Before
                     then "duplicate-inbox" else "deliverable-inbox"),
                  File    => "src/activitypub/stabbypossum_queue_messages.adb",
                  Line    => 5418,
                  Site    => "xulf-1609ac07-cac7-460c-8e22-c7502851e40c",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "enqueue-inbox")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                    & Stabbypossum_Log.Field ("activity-type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
                    & Stabbypossum_Log.Field ("inbox", Inbox)
                    & Stabbypossum_Log.Field
                      ("inbox-count-before", Integer (Before))
                    & Stabbypossum_Log.Field
                      ("inbox-count-after", Integer (Inboxes.Length))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,actor,activity-type,activity-id,inbox,"
                    & "inbox-count-before,inbox-count-after,retry");
            end;
         end if;
      end Enqueue_Inbox;

   begin


      Stabbypossum_Log.Debug_XULF
        (Context => "local-delivery.publisher",
         Event   => "semantic-children-durable",
         Reason  => "local-view-publication-complete",
         File    => "src/activitypub/stabbypossum_queue_messages.adb",
         Line    => 1,
         Site    => "xulf-9a16e7b9-7240-4eb4-8f4f-2ab6bc4adb9e",
         Extra   =>
           Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
           & Stabbypossum_Log.Field ("mutation-key", Parent_Order_Key)
           & Stabbypossum_Log.Field ("activity-type", Type_Name)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "uid,parent-job-id,mutation-key,activity-type,retry");

      if Single_Attempt then
         Stabbypossum_JSON.Unset_Field
           (Message_To_Send, "instance_single_attempt");
         Stabbypossum_JSON.Unset_Field
           (Message_To_Send,
            Stabbypossum_Legacy_Fields.Legacy ("instance_single_attempt"));
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "queue.fanout",
         Event   => "begin",
         Reason  => "recipient-resolution",
         File    => "src/activitypub/stabbypossum_queue_messages.adb",
         Line    => 4464,
         Site    => "xulf-248531f1-37fe-4a9b-90bd-af13442d6300",
         Extra   =>
           Stabbypossum_Log.Field ("action", "resolve-recipients")
           & Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
           & Stabbypossum_Log.Field ("activity-type", Type_Name)
           & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
           & Stabbypossum_Log.Field
             ("object-id", Object_ID (Object_Field (Message, "object")))
           & Stabbypossum_Log.Field
             ("object-type", Object_Type (Object_Field (Message, "object")))
           & Stabbypossum_Log.Field ("to", JSON_Debug (Object_Field (Message, "to")))
           & Stabbypossum_Log.Field ("cc", JSON_Debug (Object_Field (Message, "cc")))
           & Stabbypossum_Log.Field
             ("recipient-count", Integer (Recipients.Length))
           & Stabbypossum_Log.Field
             ("public", (if Is_Public (Message) then "true" else "false"))
           & Stabbypossum_Log.Field
             ("inbox-collection",
              (if Config.Disable_Inbox_Collection then "disabled" else "enabled"))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,activity-type,activity-id,object-id,"
           & "object-type,to,cc,recipient-count,public,inbox-collection,"
           & "retry");

      --  A local Create has already been persisted by its C2S producer, so it
      --  needs the shared-inbox round trip only when another local actor is
      --  among its recipients.  Other activity types can carry local state
      --  effects of their own (for example the Update that closes a poll) and
      --  retain the established local application path.
      if Stabbypossum_Local_Delivery_Emission_Helpers
        .Local_Shared_Inbox_Required
          (Activity_Is_Create => Type_Name = "Create",
           Activity_Is_Delete => Type_Name = "Delete")
      then
         Enqueue_Inbox (To_String (Config.Baseurl) & "/shared-inbox");
      end if;

      declare
         --  The inbox of every remote recipient, asked for together: each
         --  may be a fetch of its actor.  The rule comes first, one at a
         --  time: a blocked recipient is not asked, and one with a rule of
         --  its own is asked for its own inbox, not the shared one.
         type Recipient_Slot is record
            Remote  : Boolean := False;
            Blocked : Boolean := False;
            Own     : Boolean := False;
            Inbox   : Unbounded_String;
         end record;
         Slots : array (1 .. Natural (Recipients.Length)) of Recipient_Slot;

         procedure Ask_Inbox (Index : Positive) is
         begin
            if Slots (Index).Remote and then not Slots (Index).Blocked then
               Slots (Index).Inbox := To_Unbounded_String
                 (Stabbypossum_S2S_HTTP.Get_Actor_Inbox
                    (Config, User, Recipients (Index),
                     Shared => not Slots (Index).Own));
            end if;
         end Ask_Inbox;

         Next : Natural := 0;
      begin
         for Index in Slots'Range loop
            if not Is_Local_URL (Config, Recipients (Index)) then
               declare
                  use type Stabbypossum_Remote_Policy.Limit;
                  Rule : constant Stabbypossum_Remote_Policy.Limit :=
                    Stabbypossum_Remote_Policy_Gate.Outbound_Rule
                      (Config, To_String (User.UID), Recipients (Index),
                       With_Instance => False);
               begin
                  Slots (Index).Remote := True;
                  Slots (Index).Blocked :=
                    Stabbypossum_Remote_Policy.Is_Block (Rule);
                  Slots (Index).Own :=
                    not Slots (Index).Blocked
                    and then Rule /= Stabbypossum_Remote_Policy.No_Penalty;
               end;
            end if;
         end loop;
         Stabbypossum_Fetch_Pool.Run_All (Slots'Length, Ask_Inbox'Access);

         for Actor of Recipients loop
            Next := Next + 1;
            if Slots (Next).Remote then
               declare
                  Blocked : constant Boolean := Slots (Next).Blocked;
                  Own : constant Boolean := Slots (Next).Own;
                  Inbox : constant String := To_String (Slots (Next).Inbox);
               begin
                  --  A copy that goes nowhere did not reach its reader: its
                  --  receipt, under the actor since there is no inbox, says so.
                  if Blocked or else Inbox = "" then
                     Stabbypossum_Delivery_Receipts.Note
                       (To_String (Config.Basedir), To_String (User.UID),
                        Stabbypossum_Delivery_Receipts.Post_ID (Message), Actor,
                        Stabbypossum_Delivery_Receipts.Failed);
                  end if;
                  if Blocked then
                     Stabbypossum_Log.Info_XULF
                       (Context => "remote.policy",
                        Event   => "stopped",
                        Reason  => "blocked",
                        File    => "src/activitypub/stabbypossum_queue_messages.adb",
                        Line    => 1,
                        Site    => "xulf-19ea8e9e-4695-42af-a66d-7d545d17b7ab",
                        Extra   =>
                          Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", Actor)
                          & Stabbypossum_Log.Field ("message-type", Type_Name)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields => "uid,actor,message-type,retry");
                  elsif Inbox = "" then
                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.fanout",
                        Event   => "recipient-skipped",
                        Reason  => "no-inbox",
                        File    => "src/activitypub/stabbypossum_queue_messages.adb",
                        Line    => 4505,
                        Site    => "xulf-bcede8f7-bf60-4f4f-a320-f5f37bcdd1e4",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "skip-recipient")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                          & Stabbypossum_Log.Field ("activity-type", Type_Name)
                          & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
                          & Stabbypossum_Log.Field ("recipient-actor", Actor)
                          & Stabbypossum_Log.Field ("recipient-local", "false")
                          & Stabbypossum_Log.Field ("resolved-inbox", "n/a")
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "action,uid,actor,activity-type,activity-id,"
                          & "recipient-actor,recipient-local,resolved-inbox,"
                          & "retry");
                  else
                     Stabbypossum_Log.Debug_XULF
                       (Context => "queue.fanout",
                        Event   => "recipient-resolved",
                        Reason  => "recipient-resolved",
                        File    => "src/activitypub/stabbypossum_queue_messages.adb",
                        Line    => 4526,
                        Site    => "xulf-bbc6808f-4c8d-4f52-ba9d-73b9f9fe8b33",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "enqueue-recipient")
                          & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                          & Stabbypossum_Log.Field ("activity-type", Type_Name)
                          & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
                          & Stabbypossum_Log.Field ("recipient-actor", Actor)
                          & Stabbypossum_Log.Field ("recipient-local", "false")
                          & Stabbypossum_Log.Field ("resolved-inbox", Inbox)
                          & Stabbypossum_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "action,uid,actor,activity-type,activity-id,"
                          & "recipient-actor,recipient-local,resolved-inbox,"
                          & "retry");
                  end if;

                  if Blocked or else Inbox = "" then
                     null;
                  elsif Own then
                     if not Own_Actors.Contains (Actor) then
                        Own_Actors.Append (Actor);
                        Own_Inboxes.Append (Inbox);
                     end if;
                  else
                     Enqueue_Inbox (Inbox);
                  end if;
               end;
            else
               --  The local shared-inbox round trip exists only to apply an
               --  activity to another local recipient.  Sending every C2S
               --  Create back to ourselves creates a guaranteed 422 for
               --  remote-only direct messages: the deterministic inbound
               --  router correctly finds no local destination, and the
               --  durable output control would consequently be quarantined.
               if Stabbypossum_Local_Delivery_Emission_Helpers
                 .Local_Shared_Inbox_Required
                   (Activity_Is_Create => Type_Name = "Create",
                    Activity_Is_Delete => Type_Name = "Delete")
               then
                  Enqueue_Inbox (To_String (Config.Baseurl) & "/shared-inbox");
               end if;
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.fanout",
                  Event   => "recipient-skipped",
                  Reason  => "local-recipient",
                  File    => "src/activitypub/stabbypossum_queue_messages.adb",
                  Line    => 4551,
                  Site    => "xulf-e7ef9c2c-02e1-475d-9471-a109259a5e81",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "skip-recipient")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                    & Stabbypossum_Log.Field ("activity-type", Type_Name)
                    & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
                    & Stabbypossum_Log.Field ("recipient-actor", Actor)
                    & Stabbypossum_Log.Field ("recipient-local", "true")
                    & Stabbypossum_Log.Field ("resolved-inbox", "n/a")
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,actor,activity-type,activity-id,"
                    & "recipient-actor,recipient-local,resolved-inbox,retry");
            end if;
         end loop;
      end;

      if Matches (Type_Name, "Create|Update")
        and then Is_Public (Message)
        and then not Config.Disable_Inbox_Collection
      then
         declare
            Collected : constant String_Vectors.Vector := Inbox_List (Config);
         begin
            for Inbox of Collected loop
               declare
                  Before : constant Natural := Natural (Inboxes.Length);
               begin
                  Enqueue_Inbox (Inbox);
                  if Natural (Inboxes.Length) > Before then
                     Broadcast_Only.Append (Inboxes.Last_Element);
                  end if;
               end;
            end loop;
         end;
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "queue.fanout",
         Event   => "summary",
         Reason  => "recipient-resolution-complete",
         File    => "src/activitypub/stabbypossum_queue_messages.adb",
         Line    => 4779,
         Site    => "xulf-8044e922-98db-4826-bba8-11d3171c0d63",
         Extra   =>
           Stabbypossum_Log.Field ("action", "resolve-recipients-complete")
           & Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
           & Stabbypossum_Log.Field ("activity-type", Type_Name)
           & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
           & Stabbypossum_Log.Field
             ("object-id", Object_ID (Object_Field (Message, "object")))
           & Stabbypossum_Log.Field
             ("object-type", Object_Type (Object_Field (Message, "object")))
           & Stabbypossum_Log.Field
             ("recipient-count", Integer (Recipients.Length))
           & Stabbypossum_Log.Field
             ("recipient-list", JSON_Debug (String_Array (Recipients)))
           & Stabbypossum_Log.Field ("inbox-count", Integer (Inboxes.Length))
           & Stabbypossum_Log.Field
             ("inbox-list", JSON_Debug (String_Array (Inboxes)))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,activity-type,activity-id,object-id,"
           & "object-type,recipient-count,recipient-list,inbox-count,"
           & "inbox-list,retry");

      --  One copy per inbox, in batches of the journal: each line handed,
      --  one wait for every 64 (doc/spool-memory.md).
      Stabbypossum_Spool_IO.V2.Begin_Batch;
      for Inbox of Inboxes loop
         Stabbypossum_Log.Debug_XULF
           (Context => "queue.fanout",
            Event   => "enqueue-output",
            Reason  => "output-queue-write",
            File    => "src/activitypub/stabbypossum_queue_messages.adb",
            Line    => 4587,
            Site    => "xulf-c69047ac-e03e-48f9-a97c-b84415e09136",
            Extra   =>
              Stabbypossum_Log.Field ("action", "write-output-queue")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
              & Stabbypossum_Log.Field ("activity-type", Type_Name)
              & Stabbypossum_Log.Field ("activity-id", Object_ID (Message))
              & Stabbypossum_Log.Field
                ("object-id", Object_ID (Object_Field (Message, "object")))
              & Stabbypossum_Log.Field
                ("object-type", Object_Type (Object_Field (Message, "object")))
              & Stabbypossum_Log.Field ("inbox", Inbox)
              & Stabbypossum_Log.Field ("retry-count", 0)
              & Stabbypossum_Log.Field ("previous-status", 0)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,actor,activity-type,activity-id,object-id,"
              & "object-type,inbox,retry-count,previous-status,retry");
         if not Stabbypossum_Storage.Enqueue_Output
           (Config, User, Message_To_Send, Inbox, 0, 0, Single_Attempt,
            Broadcast => Broadcast_Only.Contains (Inbox))
         then
            declare
               Ignored : Boolean;
            begin
               Stabbypossum_Spool_IO.V2.End_Batch (Ignored);
            end;
            return False;
         end if;
      end loop;
      declare
         Batch_OK : Boolean;
      begin
         Stabbypossum_Spool_IO.V2.End_Batch (Batch_OK);
         if not Batch_OK then
            return False;
         end if;
      end;
      for Index in Own_Actors.First_Index .. Own_Actors.Last_Index loop
         if not Stabbypossum_Storage.Enqueue_Output
           (Config, User, Message_To_Send, Own_Inboxes (Index), 0, 0,
            Single_Attempt, Target_Actor => Own_Actors (Index))
         then
            return False;
         end if;
      end loop;

      --  Outbound fanout above is enqueued first, so a local-delivery
      --  failure never keeps a post from leaving.  Every output job carries a
      --  stable logical id, so replaying this parent to retry the local
      --  children never delivers twice.
      if not Publish_Authored_Mutation then
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "authored-publish-failed",
            Reason  => "durable-child-not-published",
            File    => "src/activitypub/stabbypossum_queue_messages.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
              & Stabbypossum_Log.Field ("mutation-key", Parent_Order_Key)
              & Stabbypossum_Log.Field ("activity-type", Type_Name)
              & Stabbypossum_Log.Field ("retry", "true"));
         return False;
      end if;
      if not Publish_Local_Status_Upserts then
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "status-view-publish-failed",
            Reason  => "durable-child-not-published",
            File    => "src/activitypub/stabbypossum_queue_messages.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
              & Stabbypossum_Log.Field ("mutation-key", Parent_Order_Key)
              & Stabbypossum_Log.Field ("activity-type", Type_Name)
              & Stabbypossum_Log.Field ("retry", "true"));
         return False;
      end if;
      if not Publish_Remaining_Delete_Tombstones then
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "delete-tombstone-publish-failed",
            Reason  => "durable-child-not-published",
            File    => "src/activitypub/stabbypossum_queue_messages.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
              & Stabbypossum_Log.Field ("mutation-key", Parent_Order_Key)
              & Stabbypossum_Log.Field ("activity-type", Type_Name)
              & Stabbypossum_Log.Field ("retry", "true"));
         return False;
      end if;

      if not Publish_Counter_Deltas then
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "counter-publish-failed",
            Reason  => "durable-child-not-published",
            File    => "src/activitypub/stabbypossum_queue_messages.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
              & Stabbypossum_Log.Field ("mutation-key", Parent_Order_Key)
              & Stabbypossum_Log.Field ("activity-type", Type_Name)
              & Stabbypossum_Log.Field ("retry", "true"));
         return False;
      end if;

      --  A local Delete never takes an S2S round trip through our own inbox.
      --  Canonical/legacy cleanup occurs only after its durable authored
      --  tombstone child and all remote output children have been published.
      if not Cleanup_Deleted_Status then
         return False;
      end if;

      if Is_Public (Message)
        and then To_String (User.UID) /= "relay"
        and then Type_Name = "Create"
      then
         declare
            Relay  : Stabbypossum_Storage.User;
            Object : constant Stabbypossum_JSON.Value :=
              Object_Field (Message, "object");
            ID     : constant String := Object_ID (Object);
         begin
            if ID /= ""
              and then Stabbypossum_Storage.Open_User (Config, "relay", Relay)
            then
               declare
                  Boost : constant Stabbypossum_JSON.Value :=
                    Msg_Announce (Config, Relay, ID);
               begin
                  if Stabbypossum_JSON.Kind (Boost) /= Stabbypossum_JSON.Null_Value
                    and then not Stabbypossum_Storage.Enqueue_Message
                      (Relay, Boost)
                  then
                     return False;
                  end if;
               end;
            end if;
         end;
      end if;

      return True;
   end Process_User_Message;
