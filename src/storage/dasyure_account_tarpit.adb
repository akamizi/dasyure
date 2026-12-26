with Ada.Calendar;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded;

with Dasyure_FS;
with Dasyure_Graph_Repair;
with Dasyure_JSON;
with Dasyure_Log;
with Dasyure_Policy_Levels;
with Dasyure_Remote_Policy_Rows;
with Dasyure_Storage;

package body Dasyure_Account_Tarpit is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;

   Here : constant String := "src/storage/dasyure_account_tarpit.adb";

   --  The row of the user whose Follow waits: Chill.  A row already standing on them is kept.
   function Hold (User : Dasyure_Storage.User; Actor : String)
      return Boolean
   is
      Home : constant String := To_String (User.Basedir);
   begin
      return Dasyure_Remote_Policy_Rows.Put
        (Home, Ada.Directories.Compose (Home, "policy"), Actor,
         Level    => Dasyure_Policy_Levels.Chill,
         Origin   => Dasyure_Remote_Policy_Rows.Origin_Unanswered_Follow,
         Instance => False);
   end Hold;

   --  The markers of the old tarpit: the rows written from the follows
   --  themselves have taken their place.
   procedure Drop_Markers (Base : String) is
      Dir : constant String := Ada.Directories.Compose (Base, "tarpit-accounts");
      Search : Dasyure_FS.Search_Type;
      Item : Ada.Directories.Directory_Entry_Type;
   begin
      if not Dasyure_FS.Exists (Dir) then
         return;
      end if;
      Dasyure_FS.Start_Search
        (Search, Dir, "*",
         [Ada.Directories.Ordinary_File => True, others => False]);
      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Item);
         if not Dasyure_FS.Delete_File_Under
           (Base, Ada.Directories.Full_Name (Item))
         then
            Dasyure_Log.Error_XULF
              (Context => "follow.unanswered",
               Event   => "marker-kept",
               Reason  => "old-marker-not-deleted",
               File    => Here,
               Line    => 2,
               Extra   =>
                 Dasyure_Log.Field
                   ("path", Ada.Directories.Full_Name (Item))
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "path,retry");
         end if;
      end loop;
      Dasyure_FS.End_Search (Search);
   end Drop_Markers;

   --  Nobody follows themselves.  A Follow of oneself stored before it
   --  was refused is never answered: it goes, with the row it left.
   procedure Drop_Self
     (User : Dasyure_Storage.User; Failed : in out Natural)
   is
      Self   : constant String := To_String (User.Actor);
      Home   : constant String := To_String (User.Basedir);
      Table  : constant String := Ada.Directories.Compose (Home, "policy");
      Follow : Dasyure_JSON.Value;
      Row    : Dasyure_Remote_Policy_Rows.Row;
      Found  : Boolean := False;
      OK     : Boolean := True;
   begin
      if Self = "" then
         return;
      end if;
      if Dasyure_Storage.Get_Following (User, Self, Follow) then
         Found := True;
         OK := Dasyure_Storage.Delete_Following (User, Self);
      end if;
      if Dasyure_Remote_Policy_Rows.Find (Home, Table, Self, Row)
        and then To_String (Row.Origin)
          = Dasyure_Remote_Policy_Rows.Origin_Unanswered_Follow
      then
         Found := True;
         OK := Dasyure_Remote_Policy_Rows.Remove (Home, Table, Self)
           and then OK;
      end if;
      if not Found then
         return;
      elsif OK then
         Dasyure_Log.Info_XULF
           (Context => "follow.unanswered",
            Event   => "self-follow-removed",
            Reason  => "follow-of-oneself",
            File    => Here,
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,retry");
      else
         Failed := Failed + 1;
         Dasyure_Log.Error_XULF
           (Context => "follow.unanswered",
            Event   => "self-follow-kept",
            Reason  => "follow-of-oneself-not-deleted",
            File    => Here,
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,retry");
      end if;
   exception
      when others =>
         Failed := Failed + 1;
   end Drop_Self;

   procedure Check_User
     (Base    : String;
      User    : Dasyure_Storage.User;
      Held    : in out Natural;
      Failed  : in out Natural)
   is
      Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "following");
      Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Search : Dasyure_FS.Search_Type;
      Item : Ada.Directories.Directory_Entry_Type;
   begin
      if not Dasyure_FS.Exists (Dir) then
         return;
      end if;
      Dasyure_FS.Start_Search
        (Search, Dir, "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);
      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Item);
         declare
            Path : constant String := Ada.Directories.Full_Name (Item);
            Name : constant String := Ada.Directories.Simple_Name (Item);
         begin
            --  A follow file still a Follow is one nobody answered: an
            --  Accept replaces it, a Reject removes it.
            if not (Name'Length > 7
                    and then Name (Name'Last - 6 .. Name'Last) = "_a.json")
              and then Now - Ada.Directories.Modification_Time (Path)
                > Duration (Hold_Seconds)
            then
               declare
                  Follow : constant Dasyure_JSON.Value :=
                    Dasyure_JSON.Read
                      (Dasyure_FS.Read_Text_File_Under (Base, Path));
                  Actor : constant String :=
                    Dasyure_JSON.String_Field (Follow, "object");
               begin
                  --  A Follow the graph repair sent was asked of someone
                  --  who did not know: their silence is no fault.
                  if Dasyure_JSON.String_Field (Follow, "type") = "Follow"
                    and then Actor /= ""
                    and then Actor /= To_String (User.Actor)
                    and then not Dasyure_Graph_Repair.Was_Repaired
                                   (User, Actor)
                    --  The user took the row away by hand.
                    and then not Dasyure_Storage.Is_Excused
                                   (User, Actor, Follow)
                  then
                     if Hold (User, Actor) then
                        Held := Held + 1;
                        Dasyure_Log.Info_XULF
                          (Context => "follow.unanswered",
                           Event   => "tarpit",
                           Reason  => "follow-unanswered-three-days",
                           File    => Here,
                           Line    => 1,
                           Extra   =>
                             Dasyure_Log.Field ("uid", To_String (User.UID))
                             & Dasyure_Log.Field ("actor", Actor)
                             & Dasyure_Log.Field ("hold-seconds", Hold_Seconds)
                             & Dasyure_Log.Field ("retry", "false"),
                           Required_Fields => "uid,actor,hold-seconds,retry");
                     else
                        Failed := Failed + 1;
                        Dasyure_Log.Error_XULF
                          (Context => "follow.unanswered",
                           Event   => "tarpit-failed",
                           Reason  => "unanswered-follow-row-not-written",
                           File    => Here,
                           Line    => 1,
                           Extra   =>
                             Dasyure_Log.Field ("uid", To_String (User.UID))
                             & Dasyure_Log.Field ("actor", Actor)
                             & Dasyure_Log.Field ("retry", "true"),
                           Required_Fields => "uid,actor,retry");
                     end if;
                  end if;
               end;
            end if;
         exception
            when others =>
               Failed := Failed + 1;
         end;
      end loop;
      Dasyure_FS.End_Search (Search);
   end Check_User;

   procedure Run (Config : Dasyure_Server_Config.Server_Config) is
      Base : constant String := To_String (Config.Basedir);
      User_Root : constant String := Ada.Directories.Compose (Base, "user");
      Search : Dasyure_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Held : Natural := 0;
      Failed : Natural := 0;
   begin
      if Dasyure_FS.Exists (User_Root) then
         Dasyure_FS.Start_Search
           (Search, User_Root, "*",
            [Ada.Directories.Directory => True, others => False]);
         while Dasyure_FS.More_Entries (Search) loop
            Dasyure_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               UID  : constant String := Ada.Directories.Simple_Name (Dir_Entry);
               User : Dasyure_Storage.User;
            begin
               if UID /= "." and then UID /= ".."
                 and then Dasyure_Storage.Open_User (Config, UID, User)
               then
                  Drop_Self (User, Failed);
                  Check_User (Base, User, Held, Failed);
               end if;
            end;
         end loop;
         Dasyure_FS.End_Search (Search);
      end if;
      if Failed = 0 then
         Drop_Markers (Base);
      end if;
      Dasyure_Log.Info_XULF
        (Context => "follow.unanswered",
         Event   => "run-finished",
         Reason  => "unanswered-follows-checked",
         File    => Here,
         Line    => 1,
         Extra   =>
           Dasyure_Log.Field ("held", Held)
           & Dasyure_Log.Field ("failed", Failed),
         Required_Fields => "held,failed");
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "follow.unanswered",
            Event   => "run-failed",
            Reason  => "account-tarpit-exception",
            File    => Here,
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "exception,retry");
   end Run;

end Dasyure_Account_Tarpit;
