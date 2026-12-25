with Dasyure_JSON;
separate (Dasyure_Queue)
   function Timeline_Request_Canonical
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String;
      Canonical_ID : out Dasyure_Storage.Text;
      Level  : Natural := 0) return Integer
   is
      use Dasyure_JSON;
      Data   : Dasyure_JSON.Value;
      Status : Integer := 0;
   begin
      Canonical_ID := To_Unbounded_String (ID);

      if ID = "" or else Level >= Max_Conversation_Levels then
         return Status;
      end if;

      if Dasyure_Storage.Is_Instance_Blocked (Config, ID) then
         Dasyure_Log.Info_XULF
           (Context => "queue.timeline_request",
            Event   => "reject",
            Reason  => "blocked-instance",
            File    => "src/activitypub/dasyure_queue_timeline.adb",
            Line    => 3573,
            Site    => "xulf-9c99f305-b5a8-5880-ac9f-b0b9fe741629",
            Extra   =>
              Dasyure_Log.Field ("action", "timeline-request")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("id", ID)
              & Dasyure_Log.Field ("depth", Integer (Level))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "action,uid,id,depth,retry");
         return Status;
      end if;

      if Dasyure_Storage.Get_Object (Config, ID, Data) then
         Status := 200;
      else
         Status := Dasyure_S2S_HTTP.ActivityPub_Request
           (Config, User, ID, Data);
      end if;

      if Status < 200 or else Status > 299 then
         return Status;
      end if;

      if Dasyure_JSON.Kind (Data) /= Dasyure_JSON.Object_Value then
         return 0;
      end if;

      declare
         Object : Dasyure_JSON.Value := Data;
         Kind   : Unbounded_String :=
           To_Unbounded_String (String_Field (Object, "type", "(null)"));
         NID    : Unbounded_String :=
           To_Unbounded_String (String_Field (Object, "id"));
      begin
         if To_String (Kind) = "Create" then
            declare
               Nested : constant Dasyure_JSON.Value := Object_Field (Object, "object");
            begin
               if Dasyure_JSON.Kind (Nested) = Dasyure_JSON.Object_Value then
                  Object := Nested;
                  Kind := To_Unbounded_String
                    (String_Field (Object, "type", "(null)"));
                  NID := To_Unbounded_String (String_Field (Object, "id"));
               end if;
            end;
         end if;

         --  What another address gives is not stored under this server's
         --  names, nor the other way round.
         if To_String (NID) = ""
           or else (To_String (NID) /= ID
                    and then not Dasyure_Inbound_Signature_Helpers.Same_Origin
                      (To_String (NID), ID))
         then
            return 0;
         end if;

         Canonical_ID := NID;

         if Matches
           (To_String (Kind), "Note|Page|Article|Video|Audio|Event|Question")
         then
            if Content_Match (Config, Object) then
               Dasyure_Log.Info_XULF
                 (Context => "queue.timeline_request",
                  Event   => "reject",
                  Reason  => "content-filter",
                  File    => "src/activitypub/dasyure_queue_timeline.adb",
                  Line    => 3613,
                  Site    => "xulf-85988bf5-5303-413d-8b6a-6025abf80d4e",
                  Extra   =>
                    Dasyure_Log.Field ("id", To_String (NID))
                    & Dasyure_Log.Field ("kind", To_String (Kind))
                    & Dasyure_Log.Field ("depth", Level),
                  Required_Fields => "id,kind,depth");
            elsif Hashtag_Blocked (User, Object) then
               Dasyure_Log.Info_XULF
                 (Context => "queue.timeline_request",
                  Event   => "reject",
                  Reason  => "hashtag-blocked",
                  File    => "src/activitypub/dasyure_queue_timeline.adb",
                  Line    => 3616,
                  Site    => "xulf-ffe8731b-83c0-44f2-b4aa-244424f9b9af",
                  Extra   =>
                    Dasyure_Log.Field ("id", To_String (NID))
                    & Dasyure_Log.Field ("kind", To_String (Kind))
                    & Dasyure_Log.Field ("depth", Level),
                  Required_Fields => "id,kind,depth");
            else
               declare
                  Actor : constant String := Attributed_To (Object);
                  Ancestor : constant String :=
                    In_Reply_To (Object);
                  Actor_Object : Dasyure_JSON.Value;
                  Actor_Status : Integer;
               begin
                  if Actor /= ""
                    and then not Dasyure_Delete_Evidence.Owner_Speaks_For
                      (Object)
                  then
                     Canonical_ID := Null_Unbounded_String;
                     Dasyure_Log.Info_XULF
                       (Context => "queue.timeline_request",
                        Event   => "reject",
                        Reason  => "author-of-another-origin",
                        File    => "src/activitypub/dasyure_queue_timeline.adb",
                        Line    => 1,
                        Site    => "xulf-1d63767b-6cb0-463e-ad22-be37743abf05",
                        Extra   =>
                          Dasyure_Log.Field ("id", To_String (NID))
                          & Dasyure_Log.Field ("actor", Actor)
                          & Dasyure_Log.Field ("depth", Level),
                        Required_Fields => "id,actor,depth");
                     return 0;
                  elsif Actor /= "" then
                     Actor_Status := Dasyure_S2S_HTTP.Actor_Request
                       (Config, User, Actor, Actor_Object);

                     if Actor_Status < 200 or else Actor_Status > 299 then
                        Dasyure_Log.Debug_XULF
                          (Context => "queue.timeline_request",
                           Event   => "actor-request-failed",
                           Reason  => "actor-fetch-non-2xx",
                           File    => "src/activitypub/dasyure_queue_timeline.adb",
                           Line    => 3631,
                           Site    => "xulf-1a8a6531-b4fb-4e6a-b81c-18b7468e1d66",
                           Extra   =>
                             Dasyure_Log.Field ("id", To_String (NID))
                             & Dasyure_Log.Field ("kind", To_String (Kind))
                             & Dasyure_Log.Field ("actor", Actor)
                             & Dasyure_Log.Field
                               ("actor-status", Actor_Status)
                             & Dasyure_Log.Field ("depth", Level),
                           Required_Fields =>
                             "id,kind,actor,actor-status,level");
                        if not Dasyure_Storage.Enqueue_Actor_Refresh
                          (User, Actor, 60)
                        then
                           Dasyure_Log.Error_XULF
                             (Context => "queue.timeline_request",
                              Event   => "enqueue-failed",
                              Reason  => "actor-refresh-enqueue-failed",
                              File    =>
                                "src/activitypub/dasyure_queue_timeline.adb",
                              Line    => 3905,
                              Extra   =>
                                Dasyure_Log.Field
                                  ("action", "enqueue-actor-refresh")
                                & Dasyure_Log.Field
                                  ("uid", To_String (User.UID))
                                & Dasyure_Log.Field ("actor", Actor)
                                & Dasyure_Log.Field ("id", To_String (NID))
                                & Dasyure_Log.Field ("depth", Level)
                                & Dasyure_Log.Field ("retry", "true"));
                        end if;
                     end if;

                     if not Dasyure_Storage.Object_Exists
                       (Config, To_String (NID))
                       and then not Dasyure_Storage.Add_Object
                         (Config, To_String (NID), Object)
                     then
                        return 500;
                     end if;

                     if Ancestor /= "" then
                        declare
                           Ancestor_Canonical : Dasyure_Storage.Text;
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
