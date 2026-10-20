with Ada.Exceptions;
with Ada.Strings.Unbounded;

with Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_Storage;

package body Stabbypossum_Group_Refresh is
   use Ada.Strings.Unbounded;
   use type Stabbypossum_JSON.Value_Kind;

   function String_Field
     (Object : Stabbypossum_JSON.Value; Name : String) return String is
     (if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (Object, Name)
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Object, Name))
          = Stabbypossum_JSON.String_Value
      then String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (Object, Name)))
      else "");

   procedure Refresh_Group
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Group  : String)
   is
      Fetched : Stabbypossum_JSON.Value;
      Status  : constant Integer :=
        Stabbypossum_S2S_HTTP.ActivityPub_Request (Config, User, Group, Fetched);

      procedure Log_Failure (Reason : String; Retry : String) is
      begin
         Stabbypossum_Log.Warn_XULF
           (Context => "group.refresh",
            Event   => "not-refreshed",
            Reason  => Reason,
            File    => "src/activitypub/stabbypossum_group_refresh.adb",
            Line    => 1,
            Site    => "xulf-6b2f9d48-1c7e-4a35-9e80-d4a7c3f1b526",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("community", Group)
              & Stabbypossum_Log.Field ("status", Status)
              & Stabbypossum_Log.Field ("retry", Retry),
            Required_Fields => "uid,community,status,retry");
      end Log_Failure;
   begin
      if Status = 410 then
         --  Gone, and said so: there is nothing left to follow.
         if Stabbypossum_Storage.Delete_Following (User, Group) then
            Stabbypossum_Log.Info_XULF
              (Context => "group.membership",
               Event   => "left",
               Reason  => "community-gone",
               File    => "src/activitypub/stabbypossum_group_refresh.adb",
               Line    => 1,
               Site    => "xulf-0d5e8a37-b4c2-4f19-a6d3-7e1b9c2f8a64",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("community", Group)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,community,retry");
         else
            Log_Failure ("following-not-deleted", "next-day");
         end if;
      elsif Status < 200 or else Status > 299 then
         Log_Failure ("community-unreachable", "next-day");
      elsif String_Field (Fetched, "id") /= Group
        or else String_Field (Fetched, "type") /= "Group"
      then
         Log_Failure ("not-a-group-any-more", "next-day");
      elsif not Stabbypossum_Storage.Overwrite_Object (Config, Group, Fetched)
        or else not Stabbypossum_Storage.Refresh_Following_Actor
          (User, Group, Fetched)
      then
         Log_Failure ("store-failed", "next-day");
      end if;
   end Refresh_Group;

   procedure Refresh_User (Config : Stabbypossum_Server_Config.Server_Config;
                           UID    : String)
   is
      User : Stabbypossum_Storage.User;
   begin
      if not Stabbypossum_Storage.Open_User (Config, UID, User) then
         return;
      end if;
      declare
         Followed : constant Stabbypossum_JSON.Value :=
           Stabbypossum_Storage.Contact_List (User, "following");
      begin
         for Index in 1 .. Stabbypossum_JSON.Length (Followed) loop
            declare
               Item  : constant Stabbypossum_JSON.Value :=
                 Stabbypossum_JSON.Get (Followed, Index);
               Actor : constant String :=
                 (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                  then String'(Stabbypossum_JSON.Get (Item)) else "");
               Kept  : Stabbypossum_JSON.Value;
            begin
               if Actor /= ""
                 and then Stabbypossum_Storage.Get_Following_Actor
                   (User, Actor, Kept)
                 and then String_Field (Kept, "type") = "Group"
               then
                  Refresh_Group (Config, User, Actor);
               end if;
            end;
         end loop;
      end;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "group.refresh",
            Event   => "user-failed",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/activitypub/stabbypossum_group_refresh.adb",
            Line    => 1,
            Site    => "xulf-a8c3e1f6-2d97-4b50-8f14-6e9b2d7c0a35",
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("retry", "next-day"),
            Required_Fields => "uid,retry");
   end Refresh_User;

   procedure Run_Once (Config : Stabbypossum_Server_Config.Server_Config) is
      procedure Visit (UID : String) is
      begin
         Refresh_User (Config, UID);
      end Visit;
   begin
      Stabbypossum_Storage.For_Each_Local_User (Config, Visit'Access);
   end Run_Once;
end Stabbypossum_Group_Refresh;
