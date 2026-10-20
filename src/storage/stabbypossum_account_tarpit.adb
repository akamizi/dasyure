with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Stabbypossum_FS;
with Stabbypossum_Graph_Repair;
with Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Storage;

package body Stabbypossum_Account_Tarpit is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;

   Here : constant String := "src/storage/stabbypossum_account_tarpit.adb";

   function Now_Epoch return Long_Long_Integer is
     (Long_Long_Integer
        (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)));

   function Marker (Base : String; Actor : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "tarpit-accounts"),
         GNAT.MD5.Digest (Actor)));

   --  The actor a key belongs to: the key id without its fragment.
   function Key_Actor (Key_ID : String) return String is
      Hash : constant Natural := Ada.Strings.Fixed.Index (Key_ID, "#");
   begin
      return (if Hash = 0 then Key_ID
              else Key_ID (Key_ID'First .. Hash - 1));
   end Key_Actor;

   function Remaining_Seconds (Base : String; Key_ID : String) return Natural is
      Actor : constant String := Key_Actor (Key_ID);
      Path : constant String := Marker (Base, Actor);
      Raw : Unbounded_String;
      Got : Boolean := False;
   begin
      if Actor = "" or else not Ada.Directories.Exists (Path) then
         return 0;
      end if;
      Stabbypossum_FS.Read_Exact_File_Under (Base, Path, Raw, Got);
      if not Got then
         return 0;
      end if;
      declare
         Until_At : constant Long_Long_Integer :=
           Long_Long_Integer'Value
             (Ada.Strings.Fixed.Trim (To_String (Raw), Ada.Strings.Both));
         Left : constant Long_Long_Integer := Until_At - Now_Epoch;
      begin
         return (if Left <= 0 then 0
                 elsif Left > Long_Long_Integer (Hold_Seconds)
                 then Hold_Seconds else Natural (Left));
      end;
   exception
      when others =>
         return 0;
   end Remaining_Seconds;

   function Hold (Base : String; Actor : String) return Boolean is
      Path : constant String := Marker (Base, Actor);
   begin
      return Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Containing_Directory (Path))
        and then Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Base, Path,
           Ada.Strings.Fixed.Trim
             (Long_Long_Integer'Image
                (Now_Epoch + Long_Long_Integer (Hold_Seconds)),
              Ada.Strings.Both));
   end Hold;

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
                     if Hold (Base, Actor) then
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
                           Reason  => "account-tarpit-marker-not-written",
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
