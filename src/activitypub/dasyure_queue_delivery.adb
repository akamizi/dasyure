with Dasyure_JSON;
with Dasyure_Remote_Policy;
with Dasyure_Remote_Policy_Gate;
separate (Dasyure_Queue)
   function Post_Message_To_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String;
      Msg    : Dasyure_JSON.Value) return Boolean
   is
      use type Dasyure_Remote_Policy.Limit;
      --  The same rule as through the spool: what we send goes at once,
      --  and only None stops it.  A rule that is neither means the rows
      --  could not be read: what is not social graph then goes by the
      --  spool, which asks again.
      Rule : constant Dasyure_Remote_Policy.Limit :=
        Dasyure_Remote_Policy_Gate.Outbound_Rule
          (Config, To_String (User.UID), Actor);
      Object : constant Dasyure_JSON.Value := Object_Field (Msg, "object");
      Social : constant Boolean :=
        Dasyure_Remote_Policy.Is_Social_Graph
          (String_Field (Msg, "type"), String_Field (Object, "type"));
      Result : Dasyure_S2S_HTTP.HTTP_Result;
   begin
      if Dasyure_Remote_Policy.Is_Block (Rule) then
         Dasyure_Log.Info_XULF
           (Context => "remote.policy",
            Event   => "stopped",
            Reason  => "blocked",
            File    => "src/activitypub/dasyure_queue_delivery.adb",
            Line    => 1,
            Site    => "xulf-5c631a5e-559d-47c8-a179-2a9956bad327",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", Actor)
              & Dasyure_Log.Field ("message-type", String_Field (Msg, "type"))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,actor,message-type,retry");
         return True;
      end if;

      declare
         Inbox : constant String :=
           Dasyure_S2S_HTTP.Get_Actor_Inbox (Config, User, Actor, True);
      begin
         if Inbox = "" then
            Dasyure_Log.Debug_XULF
              (Context => "queue.post-message",
               Event   => "delivery-skipped",
               Reason  => "missing-inbox",
               File    => "src/activitypub/dasyure_queue_delivery.adb",
               Line    => 14,
               Site    => "xulf-bd3f4d12-5c94-4c28-b5b3-dd846faeb357",
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("actor", Actor)
                 & Dasyure_Log.Field ("inbox", "(missing)")
                 & Dasyure_Log.Field ("message-type", String_Field (Msg, "type"))
                 & Dasyure_Log.Field ("message-id", String_Field (Msg, "id"))
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "uid,actor,inbox,message-type,message-id,retry");
            return True;
         end if;

         if not Social and then Rule /= Dasyure_Remote_Policy.No_Penalty
         then
            return Dasyure_Storage.Enqueue_Output
              (Config, User, Msg, Inbox, Target_Actor => Actor);
         end if;

         declare
            Delivery_Message : constant Dasyure_JSON.Value := Msg;
         begin
            Result := Dasyure_S2S_HTTP.Deliver
              (Config,
               User,
               Inbox,
               Dasyure_JSON.Write (Delivery_Message),
               3.0);
         end;

         Dasyure_Log.Debug_XULF
           (Context => "queue.post-message",
            Event   => "delivery-attempt",
            Reason  => "signed-post",
            File    => "src/activitypub/dasyure_queue_delivery.adb",
            Line    => 45,
            Site    => "xulf-8e1e5b7c-64ad-4d8a-be94-86e40593d541",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", Actor)
              & Dasyure_Log.Field ("inbox", Inbox)
              & Dasyure_Log.Field ("message-type", String_Field (Msg, "type"))
              & Dasyure_Log.Field ("message-id", String_Field (Msg, "id"))
              & Dasyure_Log.Field
                ("status",
                 Ada.Strings.Fixed.Trim
                   (Integer'Image (Result.Status), Ada.Strings.Left))
              & Dasyure_Log.Field
                ("content-type", To_String (Result.Content_Type))
              & Dasyure_Log.Field
                ("response-bytes", Integer (Length (Result.Payload)))
              & Dasyure_Log.Field
                ("retry", (if Result.Status >= 200 and then Result.Status <= 299
                           then "false"
                           else "true")),
            Required_Fields =>
              "uid,actor,inbox,message-type,message-id,status,"
              & "content-type,response-bytes,retry");

         if Result.Status >= 200 and then Result.Status <= 299 then
            return True;
         end if;

         return Dasyure_Storage.Enqueue_Output
           (Config, User, Msg, Inbox, 0, Result.Status,
            Target_Actor => Actor);
      end;
   end Post_Message_To_Actor;
