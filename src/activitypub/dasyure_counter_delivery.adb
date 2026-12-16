with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Dasyure_FS;
with Dasyure_JSON;
with Dasyure_Local_Delivery;
with Dasyure_Log;
with Dasyure_Queue_Publisher;
with Dasyure_Storage;
with Dasyure_URL_Helpers;

package body Dasyure_Counter_Delivery is
   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_Local_Delivery.Entry_Key_Lookup_Status;
   use type Dasyure_Local_Delivery.Journal_Recovery_Status;
   use type Dasyure_Local_Delivery.Timeline_Kind;

   function Handle_Of
     (Config : Dasyure_Server_Config.Server_Config;
      Actor  : String) return String
   is
      URL : constant String (1 .. Actor'Length) := Actor;
      Object : Dasyure_JSON.Value;
   begin
      if URL'Length = 0
        or else URL'Length > Dasyure_URL_Helpers.Max_URL_Length
      then
         return Actor;
      end if;
      declare
         Host : constant String :=
           Dasyure_URL_Helpers.Normalize_Host
             (Dasyure_URL_Helpers.Hostname_From_URL (URL));
      begin
         if Host = ""
           or else not Dasyure_Storage.Get_Object (Config, Actor, Object)
           or else Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value
         then
            return Actor;
         end if;
         declare
            Preferred : constant String :=
              Dasyure_JSON.String_Field (Object, "preferredUsername");
         begin
            if Preferred = "" then
               return Actor;
            end if;
            return "@" & Preferred & "@" & Host;
         end;
      end;
   exception
      when others =>
         return Actor;
   end Handle_Of;

   function Local_Handle
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String
   is
     ("@" & UID & "@" & To_String (Config.Host));

   function Publish
     (Config           : Dasyure_Server_Config.Server_Config;
      Parent_Job_ID    : String;
      Parent_Order_Key : String;
      Object_ID        : String;
      Kind             : Counter_Delta_Kind;
      Member           : String) return Boolean
   is
      --  The parent's own key already orders the projection upsert this
      --  parent may publish for the same entry; the delta must be strictly
      --  later so it merges into that projection instead of replaying it.
      Mutation_Key : constant String :=
        Dasyure_Local_Delivery_Helpers.Successor_Order_Key
          (Parent_Order_Key);
      Empty : constant Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
      Published : Natural := 0;
      Skipped   : Natural := 0;
      Failed    : Boolean := False;

      procedure Log
        (Level_Error : Boolean;
         Event       : String;
         Reason      : String;
         Timeline    : String;
         Owner       : String;
         Detail      : String)
      is
         Extra : constant String :=
           Dasyure_Log.Field ("parent-job-id", Parent_Job_ID)
           & Dasyure_Log.Field
             ("kind", Dasyure_Local_Delivery_Helpers.Counter_Name (Kind))
           & Dasyure_Log.Field ("object-id", Object_ID)
           & Dasyure_Log.Field ("member", Member)
           & Dasyure_Log.Field ("timeline", Timeline)
           & Dasyure_Log.Field ("owner", (if Owner = "" then "n/a" else Owner))
           & Dasyure_Log.Field ("status", Detail)
           & Dasyure_Log.Field
             ("retry", (if Level_Error then "true" else "false"));
         Required : constant String :=
           "parent-job-id,kind,object-id,member,timeline,owner,status,retry";
      begin
         if Level_Error then
            Dasyure_Log.Error_XULF
              (Context => "local-delivery.counter",
               Event   => Event,
               Reason  => Reason,
               File    => "src/activitypub/dasyure_counter_delivery.adb",
               Line    => 1,
               Site    => "xulf-7d3c9f52-1a6e-4b08-9c4d-2e5f8a7b6c31",
               Extra   => Extra,
               Required_Fields => Required);
         else
            Dasyure_Log.Debug_XULF
              (Context => "local-delivery.counter",
               Event   => Event,
               Reason  => Reason,
               File    => "src/activitypub/dasyure_counter_delivery.adb",
               Line    => 1,
               Site    => "xulf-9e2b4d76-3f18-4c5a-8d07-6a1c3e9f5b24",
               Extra   => Extra,
               Required_Fields => Required);
         end if;
      end Log;

      procedure Deliver
        (Target   : Dasyure_Local_Delivery.Delivery_Target;
         Timeline : Dasyure_Local_Delivery.Timeline_Kind;
         UID      : String)
      is
         Name : constant String :=
           Dasyure_Local_Delivery_Helpers.Timeline_Name (Timeline);
         Entry_ID  : Unbounded_String;
         Entry_Key : Unbounded_String;
         Live      : Boolean;
         Lookup    : Dasyure_Local_Delivery.Entry_Key_Lookup_Status;
         Records   : Natural := 0;
         Recovery  : Dasyure_Local_Delivery.Journal_Recovery_Status;
      begin
         Dasyure_Local_Delivery.Find_Entry_Identity
           (Target, Object_ID, Entry_ID, Entry_Key, Live, Lookup);
         if Lookup =
           Dasyure_Local_Delivery.Entry_Key_Journal_Not_Recovered
         then
            Dasyure_Local_Delivery.Recover_Journal
              (Target, Records, Recovery);
            if Recovery not in
              Dasyure_Local_Delivery.Journal_Recovery_Ready
              | Dasyure_Local_Delivery.Journal_Recovery_Empty
            then
               Log (True, "lookup-failed", "journal-recovery", Name, UID,
                    Dasyure_Local_Delivery.Journal_Recovery_Status'Image
                      (Recovery));
               Failed := True;
               return;
            end if;
            Dasyure_Local_Delivery.Find_Entry_Identity
              (Target, Object_ID, Entry_ID, Entry_Key, Live, Lookup);
         end if;

         case Lookup is
            when Dasyure_Local_Delivery.Entry_Key_Found =>
               if not Live then
                  Skipped := Skipped + 1;
                  Log (False, "skipped", "entry-deleted", Name, UID, "");
                  return;
               end if;
            when Dasyure_Local_Delivery.Entry_Key_Not_Found =>
               Skipped := Skipped + 1;
               Log (False, "skipped", "entry-absent", Name, UID, "");
               return;
            when others =>
               Log (True, "lookup-failed", "entry-identity", Name, UID,
                    Dasyure_Local_Delivery.Entry_Key_Lookup_Status'Image
                      (Lookup));
               Failed := True;
               return;
         end case;

         if Dasyure_Queue_Publisher.Publish_Local_Delivery
           (Base            => To_String (Config.Basedir),
            UID             => UID,
            Parent_Job_ID   => Parent_Job_ID,
            Timeline        => Timeline,
            Operation       => Dasyure_Local_Delivery.Upsert_Operation,
            Entry_Key       => To_String (Entry_Key),
            Mutation_Key    => Mutation_Key,
            Entry_ID        => To_String (Entry_ID),
            Object_ID       => Object_ID,
            Revision        => "",
            Projection_Type => Dasyure_Local_Delivery.Status_Projection,
            Projection      => Empty,
            Counter_Kind    => Kind,
            Counter_Value   => Member)
         then
            Published := Published + 1;
         else
            Log (True, "publish-failed", "durable-child-not-published",
                 Name, UID, "");
            Failed := True;
         end if;
      end Deliver;

      procedure Deliver_User (Path : String) is
         UID  : constant String := Ada.Directories.Simple_Name (Path);
         User : Dasyure_Storage.User;
      begin
         if not Dasyure_Storage.Open_User (Config, UID, User) then
            return;
         end if;
         for Timeline in Dasyure_Local_Delivery.Timeline_Kind loop
            if Timeline in Dasyure_Local_Delivery.Home_Timeline
              | Dasyure_Local_Delivery.Authored_Timeline
              | Dasyure_Local_Delivery.Groups_Timeline
            then
               Deliver
                 (Dasyure_Local_Delivery.User_Target (User, Timeline),
                  Timeline, UID);
            end if;
         end loop;
      end Deliver_User;
   begin
      if Object_ID = "" or else Member = "" or else Mutation_Key = "" then
         Log (True, "rejected", "invalid-delta", "n/a", "",
              (if Mutation_Key = "" then "order-key-exhausted" else "empty"));
         return False;
      end if;

      Deliver
        (Dasyure_Local_Delivery.Federated_Target (Config),
         Dasyure_Local_Delivery.Federated_Timeline, "");
      if not Dasyure_FS.Scan_Immediate_Subdirectories_Under
        (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
         Deliver_User'Access)
      then
         Log (True, "scan-failed", "user-directory-scan", "n/a", "", "");
         Failed := True;
      end if;

      Dasyure_Log.Info_XULF
        (Context => "local-delivery.counter",
         Event   => "published",
         Reason  => Dasyure_Local_Delivery_Helpers.Counter_Name (Kind),
         File    => "src/activitypub/dasyure_counter_delivery.adb",
         Line    => 1,
         Site    => "xulf-5a8e1c47-2b9d-4f36-a0e3-8c7d6b2f4e19",
         Extra   =>
           Dasyure_Log.Field ("parent-job-id", Parent_Job_ID)
           & Dasyure_Log.Field ("object-id", Object_ID)
           & Dasyure_Log.Field ("member", Member)
           & Dasyure_Log.Field ("timelines-published", Published)
           & Dasyure_Log.Field ("timelines-skipped", Skipped)
           & Dasyure_Log.Field ("retry", (if Failed then "true" else "false")),
         Required_Fields =>
           "parent-job-id,object-id,member,timelines-published,"
           & "timelines-skipped,retry");
      return not Failed;
   exception
      when others =>
         return False;
   end Publish;
end Dasyure_Counter_Delivery;
