with Stabbypossum_JSON;
separate (Stabbypossum_Queue)
   function Timeline_Request_Canonical
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Canonical_ID : out Stabbypossum_Storage.Text;
      Level  : Natural := 0) return Integer
   is
      use Stabbypossum_JSON;
      Data   : Stabbypossum_JSON.Value;
      Status : Integer := 0;
   begin
      Canonical_ID := To_Unbounded_String (ID);

      if ID = "" or else Level >= Max_Conversation_Levels then
         return Status;
      end if;

      if Stabbypossum_Storage.Is_Instance_Blocked (Config, ID) then
         Stabbypossum_Log.Debug_XULF
           (Context => "queue.timeline_request",
            Event   => "reject",
            Reason  => "blocked-instance",
            File    => "src/activitypub/stabbypossum_queue_timeline.adb",
            Line    => 3573,
            Site    => "xulf-9c99f305-b5a8-5880-ac9f-b0b9fe741629",
            Extra   =>
              Stabbypossum_Log.Field ("action", "timeline-request")
              & Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("id", ID)
              & Stabbypossum_Log.Field ("level", Integer (Level))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "action,uid,id,level,retry");
         return Status;
      end if;

      if Stabbypossum_Storage.Get_Object (Config, ID, Data) then
         Status := 200;
      else
         Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
           (Config, User, ID, Data);
      end if;

      if Status < 200 or else Status > 299 then
         return Status;
      end if;

      if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value then
         return 0;
      end if;

      declare
         Object : Stabbypossum_JSON.Value := Data;
         Kind   : Unbounded_String :=
           To_Unbounded_String (String_Field (Object, "type", "(null)"));
         NID    : Unbounded_String :=
           To_Unbounded_String (String_Field (Object, "id"));
      begin
         if To_String (Kind) = "Create" then
            declare
               Nested : constant Stabbypossum_JSON.Value := Object_Field (Object, "object");
            begin
               if Stabbypossum_JSON.Kind (Nested) = Stabbypossum_JSON.Object_Value then
                  Object := Nested;
                  Kind := To_Unbounded_String
                    (String_Field (Object, "type", "(null)"));
                  NID := To_Unbounded_String (String_Field (Object, "id"));
               end if;
            end;
         end if;

         if To_String (NID) = "" then
            return 0;
         end if;

         Canonical_ID := NID;

         if Matches
           (To_String (Kind), "Note|Page|Article|Video|Audio|Event|Question")
         then
            if Content_Match (Config, Object) then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.timeline_request",
                  Event   => "reject",
                  Reason  => "content-filter",
                  File    => "src/activitypub/stabbypossum_queue_timeline.adb",
                  Line    => 3613,
                  Site    => "xulf-85988bf5-5303-413d-8b6a-6025abf80d4e",
                  Extra   =>
                    Stabbypossum_Log.Field ("id", To_String (NID))
                    & Stabbypossum_Log.Field ("kind", To_String (Kind))
                    & Stabbypossum_Log.Field ("level", Level),
                  Required_Fields => "id,kind,level");
            elsif Hashtag_Blocked (User, Object) then
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.timeline_request",
                  Event   => "reject",
                  Reason  => "hashtag-blocked",
                  File    => "src/activitypub/stabbypossum_queue_timeline.adb",
                  Line    => 3616,
                  Site    => "xulf-ffe8731b-83c0-44f2-b4aa-244424f9b9af",
                  Extra   =>
                    Stabbypossum_Log.Field ("id", To_String (NID))
                    & Stabbypossum_Log.Field ("kind", To_String (Kind))
                    & Stabbypossum_Log.Field ("level", Level),
                  Required_Fields => "id,kind,level");
            else
               declare
                  Actor : constant String := Attributed_To (Object);
                  Ancestor : constant String :=
                    In_Reply_To (Object);
                  Actor_Object : Stabbypossum_JSON.Value;
                  Actor_Status : Integer;
               begin
                  if Actor /= "" then
                     Actor_Status := Stabbypossum_S2S_HTTP.Actor_Request
                       (Config, User, Actor, Actor_Object);

                     if Actor_Status < 200 or else Actor_Status > 299 then
                        Stabbypossum_Log.Debug_XULF
                          (Context => "queue.timeline_request",
                           Event   => "actor-request-failed",
                           Reason  => "actor-fetch-non-2xx",
                           File    => "src/activitypub/stabbypossum_queue_timeline.adb",
                           Line    => 3631,
                           Site    => "xulf-1a8a6531-b4fb-4e6a-b81c-18b7468e1d66",
                           Extra   =>
                             Stabbypossum_Log.Field ("id", To_String (NID))
                             & Stabbypossum_Log.Field ("kind", To_String (Kind))
                             & Stabbypossum_Log.Field ("actor", Actor)
                             & Stabbypossum_Log.Field
                               ("actor-status", Actor_Status)
                             & Stabbypossum_Log.Field ("level", Level),
                           Required_Fields =>
                             "id,kind,actor,actor-status,level");
                        if not Stabbypossum_Storage.Enqueue_Actor_Refresh
                          (User, Actor, 60)
                        then
                           Stabbypossum_Log.Error_XULF
                             (Context => "queue.timeline_request",
                              Event   => "enqueue-failed",
                              Reason  => "actor-refresh-enqueue-failed",
                              File    =>
                                "src/activitypub/stabbypossum_queue_timeline.adb",
                              Line    => 3905,
                              Extra   =>
                                Stabbypossum_Log.Field
                                  ("action", "enqueue-actor-refresh")
                                & Stabbypossum_Log.Field
                                  ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field ("id", To_String (NID))
                                & Stabbypossum_Log.Field ("level", Level)
                                & Stabbypossum_Log.Field ("retry", "true"));
                        end if;
                     end if;

                     if not Stabbypossum_Storage.Object_Exists
                       (Config, To_String (NID))
                       and then not Stabbypossum_Storage.Add_Object
                         (Config, To_String (NID), Object)
                     then
                        return 500;
                     end if;

                     if Ancestor /= "" then
                        declare
                           Ancestor_Canonical : Stabbypossum_Storage.Text;
                           Ignored : constant Integer :=
                             Timeline_Request_Canonical
                               (Config,
                                User,
                                Ancestor,
                                Ancestor_Canonical,
                                Level + 1);
                        begin
                           null;
                        end;
                     end if;
                  end if;
               end;
            end if;
         end if;
      end;

      return Status;
   end Timeline_Request_Canonical;
