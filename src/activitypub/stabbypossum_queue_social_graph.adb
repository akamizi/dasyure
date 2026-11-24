with Ada.Calendar.Conversions;
with Stabbypossum_JSON;
separate (Stabbypossum_Queue)
   function Migrate_Account
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Target : String := "") return Boolean
   is
      New_Account : constant String :=
        (if Target /= "" then Target
         else String_Field (User_Config (User), "alias"));
      Moved_User : Stabbypossum_Storage.User;
      New_Actor : Stabbypossum_JSON.Value;
      Status    : Integer;
   begin
      if Length (User.Moved_To) > 0
        or else Stabbypossum_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account))
      then
         Stabbypossum_Log.Warn_XULF
           (Context => "queue.migrate",
            Event   => "rejected",
            Reason  =>
              (if Length (User.Moved_To) > 0 then "already-moved"
               else "administrator-account"),
            File    => "src/activitypub/stabbypossum_queue_social_graph.adb",
            Line    => 1,
            Site    => "xulf-263cbe98-b851-4634-8587-fbc7af11a937",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,retry");
         return False;
      end if;

      if New_Account = "" then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.migrate",
            Event   => "rejected",
            Reason  => "alias-not-set",
            File    => "src/activitypub/stabbypossum_queue_social_graph.adb",
            Line    => 12,
            Site    => "xulf-f09e1036-84ed-445c-9052-5e1b94b4ecf3",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
              & Stabbypossum_Log.Field ("alias", "(empty)"),
            Required_Fields => "uid,actor,alias");
         return False;
      end if;

      Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
        (Config, User, New_Account, New_Actor);

      if Status < 200 or else Status > 299 then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.migrate",
            Event   => "rejected",
            Reason  => "actor-fetch-failed",
            File    => "src/activitypub/stabbypossum_queue_social_graph.adb",
            Line    => 30,
            Site    => "xulf-519edabf-51f2-4ff4-8301-0fea9dc0fdf6",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
              & Stabbypossum_Log.Field ("target-actor", New_Account)
              & Stabbypossum_Log.Field
                ("status",
                 Ada.Strings.Fixed.Trim
                   (Integer'Image (Status), Ada.Strings.Left))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "uid,actor,target-actor,status,retry");
         return False;
      end if;

      if Stabbypossum_JSON.Kind (New_Actor) /= Stabbypossum_JSON.Object_Value then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.migrate",
            Event   => "rejected",
            Reason  => "actor-not-object",
            File    => "src/activitypub/stabbypossum_queue_social_graph.adb",
            Line    => 51,
            Site    => "xulf-8ee90cb9-bd06-432d-853b-258542447ec1",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
              & Stabbypossum_Log.Field ("target-actor", New_Account)
              & Stabbypossum_Log.Field
                ("actor-kind", Stabbypossum_JSON.Value_Kind'Image
                   (Stabbypossum_JSON.Kind (New_Actor)))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "uid,actor,target-actor,actor-kind,retry");
         return False;
      end if;

      if not Stabbypossum_Storage.Overwrite_Object
        (Config, New_Account, New_Actor)
      then
         return False;
      end if;

      if not Value_Contains
        (Object_Field (New_Actor, "alsoKnownAs"), To_String (User.Actor))
      then
         Stabbypossum_Log.Info_XULF
           (Context => "queue.migrate",
            Event   => "rejected",
            Reason  => "missing-also-known-as",
            File    => "src/activitypub/stabbypossum_queue_social_graph.adb",
            Line    => 79,
            Site    => "xulf-8d1c887c-383e-46f8-ac8e-6fd8b0980545",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
              & Stabbypossum_Log.Field ("target-actor", New_Account)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,actor,target-actor,retry");
         return False;
      end if;

      --  Marked first: the Update carries movedTo, and from here on only
      --  the Move, Updates of the actor, Undo, Delete and Reject leave.
      if not Stabbypossum_Storage.Set_User_Moved
          (User, New_Account,
           Long_Long_Integer
             (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)))
        or else not Stabbypossum_Storage.Open_User
          (Config, To_String (User.UID), Moved_User)
        or else not Enqueue_Actor_Update (Config, Moved_User)
      then
         Stabbypossum_Log.Error_XULF
           (Context => "queue.migrate",
            Event   => "failed",
            Reason  => "moved-not-recorded",
            File    => "src/activitypub/stabbypossum_queue_social_graph.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("target-actor", New_Account)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "uid,target-actor,retry");
         return False;
      end if;

      Stabbypossum_Log.Info_XULF
        (Context => "queue.migrate",
         Event   => "moved",
         Reason  => "fep-7628-move",
         File    => "src/activitypub/stabbypossum_queue_social_graph.adb",
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("target-actor", New_Account)
           & Stabbypossum_Log.Field ("retire-after-days", Moved_Account_Days)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "uid,target-actor,retire-after-days,retry");

      declare
         Move      : constant Stabbypossum_JSON.Value :=
           Msg_Move (User, New_Account);
         Followers : constant String_Vectors.Vector := Follower_List (User);
      begin
         for Actor of Followers loop
            declare
               Inbox : constant String :=
                 Stabbypossum_S2S_HTTP.Get_Actor_Inbox
                   (Config, User, Actor, False);
            begin
               if Inbox = "" then
                  Stabbypossum_Log.Debug_XULF
                    (Context => "queue.migrate",
                     Event   => "follower-skipped",
                     Reason  => "missing-inbox",
                     File    => "src/activitypub/stabbypossum_queue_social_graph.adb",
                     Line    => 106,
                     Site    => "xulf-4f18093e-4ee6-4cc0-85b5-1b4aad63dbe3",
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field
                         ("migrating-actor", To_String (User.Actor))
                       & Stabbypossum_Log.Field ("follower", Actor)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "uid,migrating-actor,follower,retry");
               elsif not Stabbypossum_Storage.Enqueue_Output
                 (Config, User, Move, Inbox, 0, 0)
               then
                  return False;
               end if;
            end;
         end loop;
      end;

      return True;
   end Migrate_Account;
