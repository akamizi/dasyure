with Ada.Calendar;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded;

with Stabbypossum_FS;
with Stabbypossum_Graph_Repair;
with Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Policy_Reasons;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Storage;

package body Stabbypossum_Account_Tarpit is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;

   Here : constant String := "src/storage/stabbypossum_account_tarpit.adb";

   --  The row of the user whose Follow waits: "unanswered follow", three
   --  days and three a day.  A row already standing on them is kept.
   function Hold (User : Stabbypossum_Storage.User; Actor : String)
      return Boolean
   is
      Home : constant String := To_String (User.Basedir);
   begin
      return Stabbypossum_Remote_Policy_Rows.Put
        (Home, Ada.Directories.Compose (Home, "policy"), Actor,
         Reason   => Stabbypossum_Policy_Reasons.Name
           (Stabbypossum_Policy_Reasons.Unanswered_Follow),
         Origin   => Stabbypossum_Remote_Policy_Rows.Origin_Unanswered_Follow,
         Instance => False);
   end Hold;

   --  The markers of the old tarpit: the rows written from the follows
   --  themselves have taken their place.
   procedure Drop_Markers (Base : String) is
      Dir : constant String := Ada.Directories.Compose (Base, "tarpit-accounts");
      Search : Stabbypossum_FS.Search_Type;
      Item : Ada.Directories.Directory_Entry_Type;
   begin
      if not Stabbypossum_FS.Exists (Dir) then
         return;
      end if;
      Stabbypossum_FS.Start_Search
        (Search, Dir, "*",
         [Ada.Directories.Ordinary_File => True, others => False]);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Item);
         if not Stabbypossum_FS.Delete_File_Under
           (Base, Ada.Directories.Full_Name (Item))
         then
            Stabbypossum_Log.Error_XULF
              (Context => "follow.unanswered",
               Event   => "marker-kept",
               Reason  => "old-marker-not-deleted",
               File    => Here,
               Line    => 2,
               Extra   =>
                 Stabbypossum_Log.Field
                   ("path", Ada.Directories.Full_Name (Item))
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "path,retry");
         end if;
      end loop;
      Stabbypossum_FS.End_Search (Search);
   end Drop_Markers;

   procedure Check_User
     (Base    : String;
      User    : Stabbypossum_Storage.User;
      Held    : in out Natural;
      Failed  : in out Natural)
   is
      Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "following");
      Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Search : Stabbypossum_FS.Search_Type;
      Item : Ada.Directories.Directory_Entry_Type;
   begin
      if not Stabbypossum_FS.Exists (Dir) then
         return;
      end if;
      Stabbypossum_FS.Start_Search
        (Search, Dir, "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Item);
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
                  Follow : constant Stabbypossum_JSON.Value :=
                    Stabbypossum_JSON.Read
                      (Stabbypossum_FS.Read_Text_File_Under (Base, Path));
                  Actor : constant String :=
                    Stabbypossum_JSON.String_Field (Follow, "object");
               begin
                  --  A Follow the graph repair sent was asked of someone
                  --  who did not know: their silence is no fault.
                  if Stabbypossum_JSON.String_Field (Follow, "type") = "Follow"
                    and then Actor /= ""
                    and then not Stabbypossum_Graph_Repair.Was_Repaired
                                   (User, Actor)
                  then
                     if Hold (User, Actor) then
                        Held := Held + 1;
                        Stabbypossum_Log.Info_XULF
                          (Context => "follow.unanswered",
                           Event   => "tarpit",
                           Reason  => "follow-unanswered-three-days",
                           File    => Here,
                           Line    => 1,
                           Extra   =>
                             Stabbypossum_Log.Field ("uid", To_String (User.UID))
                             & Stabbypossum_Log.Field ("actor", Actor)
                             & Stabbypossum_Log.Field ("hold-seconds", Hold_Seconds)
                             & Stabbypossum_Log.Field ("retry", "false"),
                           Required_Fields => "uid,actor,hold-seconds,retry");
                     else
                        Failed := Failed + 1;
                        Stabbypossum_Log.Error_XULF
                          (Context => "follow.unanswered",
                           Event   => "tarpit-failed",
                           Reason  => "unanswered-follow-row-not-written",
                           File    => Here,
                           Line    => 1,
                           Extra   =>
                             Stabbypossum_Log.Field ("uid", To_String (User.UID))
                             & Stabbypossum_Log.Field ("actor", Actor)
                             & Stabbypossum_Log.Field ("retry", "true"),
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
      Stabbypossum_FS.End_Search (Search);
   end Check_User;

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config) is
      Base : constant String := To_String (Config.Basedir);
      User_Root : constant String := Ada.Directories.Compose (Base, "user");
      Search : Stabbypossum_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Held : Natural := 0;
      Failed : Natural := 0;
   begin
      if Stabbypossum_FS.Exists (User_Root) then
         Stabbypossum_FS.Start_Search
           (Search, User_Root, "*",
            [Ada.Directories.Directory => True, others => False]);
         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               UID  : constant String := Ada.Directories.Simple_Name (Dir_Entry);
               User : Stabbypossum_Storage.User;
            begin
               if UID /= "." and then UID /= ".."
                 and then Stabbypossum_Storage.Open_User (Config, UID, User)
               then
                  Check_User (Base, User, Held, Failed);
               end if;
            end;
         end loop;
         Stabbypossum_FS.End_Search (Search);
      end if;
      if Failed = 0 then
         Drop_Markers (Base);
      end if;
      Stabbypossum_Log.Info_XULF
        (Context => "follow.unanswered",
         Event   => "run-finished",
         Reason  => "unanswered-follows-checked",
         File    => Here,
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("held", Held)
           & Stabbypossum_Log.Field ("failed", Failed),
         Required_Fields => "held,failed");
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "follow.unanswered",
            Event   => "run-failed",
            Reason  => "account-tarpit-exception",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "exception,retry");
   end Run;

end Stabbypossum_Account_Tarpit;
