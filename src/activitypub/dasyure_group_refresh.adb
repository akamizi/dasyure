with Ada.Exceptions;
with Ada.Strings.Unbounded;

with Dasyure_JSON;
with Dasyure_Log;
with Dasyure_S2S_HTTP;
with Dasyure_Storage;

package body Dasyure_Group_Refresh is
   use Ada.Strings.Unbounded;
   use type Dasyure_JSON.Value_Kind;

   function String_Field
     (Object : Dasyure_JSON.Value; Name : String) return String is
     (if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Object, Name)
        and then Dasyure_JSON.Kind (Dasyure_JSON.Field (Object, Name))
          = Dasyure_JSON.String_Value
      then String'(Dasyure_JSON.Get (Dasyure_JSON.Field (Object, Name)))
      else "");

   procedure Refresh_Group
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Group  : String)
   is
      Fetched : Dasyure_JSON.Value;
      Status  : constant Integer :=
        Dasyure_S2S_HTTP.ActivityPub_Request (Config, User, Group, Fetched);

      procedure Log_Failure (Reason : String; Retry : String) is
      begin
         Dasyure_Log.Warn_XULF
           (Context => "group.refresh",
            Event   => "not-refreshed",
            Reason  => Reason,
            File    => "src/activitypub/dasyure_group_refresh.adb",
            Line    => 1,
            Site    => "xulf-6b2f9d48-1c7e-4a35-9e80-d4a7c3f1b526",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("community", Group)
              & Dasyure_Log.Field ("status", Status)
              & Dasyure_Log.Field ("retry", Retry),
            Required_Fields => "uid,community,status,retry");
      end Log_Failure;
   begin
      if Status = 410 then
         --  Gone, and said so: there is nothing left to follow.
         if Dasyure_Storage.Delete_Following (User, Group) then
            Dasyure_Log.Info_XULF
              (Context => "group.membership",
               Event   => "left",
               Reason  => "community-gone",
               File    => "src/activitypub/dasyure_group_refresh.adb",
               Line    => 1,
               Site    => "xulf-0d5e8a37-b4c2-4f19-a6d3-7e1b9c2f8a64",
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("community", Group)
                 & Dasyure_Log.Field ("retry", "false"),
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
      elsif not Dasyure_Storage.Overwrite_Object (Config, Group, Fetched)
        or else not Dasyure_Storage.Refresh_Following_Actor
          (User, Group, Fetched)
      then
         Log_Failure ("store-failed", "next-day");
      end if;
   end Refresh_Group;

   procedure Refresh_User (Config : Dasyure_Server_Config.Server_Config;
                           UID    : String)
   is
      User : Dasyure_Storage.User;
   begin
      if not Dasyure_Storage.Open_User (Config, UID, User) then
         return;
      end if;
      declare
         Followed : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Contact_List (User, "following");
      begin
         for Index in 1 .. Dasyure_JSON.Length (Followed) loop
            declare
               Item  : constant Dasyure_JSON.Value :=
                 Dasyure_JSON.Get (Followed, Index);
               Actor : constant String :=
                 (if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                  then String'(Dasyure_JSON.Get (Item)) else "");
               Kept  : Dasyure_JSON.Value;
            begin
               if Actor /= ""
                 and then Dasyure_Storage.Get_Following_Actor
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
         Dasyure_Log.Error_XULF
           (Context => "group.refresh",
            Event   => "user-failed",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/activitypub/dasyure_group_refresh.adb",
            Line    => 1,
            Site    => "xulf-a8c3e1f6-2d97-4b50-8f14-6e9b2d7c0a35",
            Extra   =>
              Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field ("retry", "next-day"),
            Required_Fields => "uid,retry");
   end Refresh_User;

   procedure Run_Once (Config : Dasyure_Server_Config.Server_Config) is
      procedure Visit (UID : String) is
      begin
         Refresh_User (Config, UID);
      end Visit;
   begin
      Dasyure_Storage.For_Each_Local_User (Config, Visit'Access);
   end Run_Once;
end Dasyure_Group_Refresh;
