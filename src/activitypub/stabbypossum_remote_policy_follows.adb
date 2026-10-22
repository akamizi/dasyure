with Ada.Calendar;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with Stabbypossum_FS;
with Stabbypossum_Log;
with Stabbypossum_Queue;
with Stabbypossum_Remote_Policy;
with Stabbypossum_Storage;
with Stabbypossum_URL_Helpers;

package body Stabbypossum_Remote_Policy_Follows is

   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;

   package Rows renames Stabbypossum_Remote_Policy_Rows;

   Unix_Epoch : constant Ada.Calendar.Time :=
     Ada.Calendar.Time_Of (1970, 1, 1, 0.0);

   function Now_Epoch return Stabbypossum_Sweep_Schedule.Epoch_Seconds is
      Raw : constant Long_Long_Integer :=
        Long_Long_Integer (Ada.Calendar.Clock - Unix_Epoch);
   begin
      if Raw <= 0 then
         return 0;
      elsif Raw >= Stabbypossum_Sweep_Schedule.Epoch_Seconds'Last then
         return Stabbypossum_Sweep_Schedule.Epoch_Seconds'Last;
      end if;
      return Stabbypossum_Sweep_Schedule.Epoch_Seconds (Raw);
   exception
      when others =>
         return 0;
   end Now_Epoch;

   function Run_Marker (Base : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "policy-follows"), "last-run"));

   function Seconds_Since_Run
     (Base : String) return Stabbypossum_Sweep_Schedule.Clock_Seconds
   is
      Raw     : Unbounded_String;
      Got     : Boolean := False;
      Then_At : Long_Long_Integer;
   begin
      Stabbypossum_FS.Read_Exact_File_Under (Base, Run_Marker (Base), Raw, Got);
      if not Got then
         return Stabbypossum_Sweep_Schedule.Clock_Seconds'Last;
      end if;
      Then_At := Long_Long_Integer'Value
        (Ada.Strings.Fixed.Trim (To_String (Raw), Ada.Strings.Both));
      if Then_At < 0
        or else Then_At > Stabbypossum_Sweep_Schedule.Epoch_Seconds'Last
      then
         return Stabbypossum_Sweep_Schedule.Clock_Seconds'Last;
      end if;
      return Stabbypossum_Sweep_Schedule.Elapsed
        (Stabbypossum_Sweep_Schedule.Epoch_Seconds (Then_At), Now_Epoch);
   exception
      when others =>
         return Stabbypossum_Sweep_Schedule.Clock_Seconds'Last;
   end Seconds_Since_Run;

   procedure Note_Run (Base : String) is
      File : constant String := Run_Marker (Base);
   begin
      if not
        (Stabbypossum_FS.Create_Path_Under
           (Base, Ada.Directories.Containing_Directory (File))
         and then Stabbypossum_FS.Write_Text_File_Under
           (Base, File,
            Ada.Strings.Fixed.Trim
              (Long_Long_Integer'Image (Long_Long_Integer (Now_Epoch)),
               Ada.Strings.Both)))
      then
         Stabbypossum_Log.Error_XULF
           (Context => "remote-policy.follows",
            Event   => "marker-not-written",
            Reason  => "run-marker-write-failed",
            File    => "src/activitypub/stabbypossum_remote_policy_follows.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("path", File)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "path,retry");
      end if;
   end Note_Run;

   procedure Sever
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Item   : Stabbypossum_Remote_Policy_Rows.Row)
   is
      Target : constant String := To_String (Item.Target);
      User   : Stabbypossum_Storage.User;
   begin
      if not Stabbypossum_Remote_Policy.Is_Block
        (Rows.Effective (Item, Instance => UID = ""))
      then
         return;
      end if;

      if UID = "" then
         Stabbypossum_Queue.Sever_Instance_Follows
           (Config, Stabbypossum_URL_Helpers.Normalize_Host (Target));
      elsif Stabbypossum_Storage.Open_User (Config, UID, User) then
         --  The Undo and the Reject are written as for any unfollow;
         --  the gate stops them, as everything else to a blocked side.
         Stabbypossum_Queue.Sever_Follows (Config, User, Target);
      end if;
   end Sever;

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config) is
      Base      : constant String := To_String (Config.Basedir);
      User_Root : constant String := Ada.Directories.Compose (Base, "user");
      Search    : Stabbypossum_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Filter    : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Directory => True, others => False];
      Search_Open : Boolean := False;

      procedure Table_Failed (Table : String) is
      begin
         Stabbypossum_Log.Error_XULF
           (Context => "remote-policy.follows",
            Event   => "scan-failed",
            Reason  => "table-unreadable",
            File    => "src/activitypub/stabbypossum_remote_policy_follows.adb",
            Line    => 2,
            Extra   =>
              Stabbypossum_Log.Field ("path", Table)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "path,retry");
      end Table_Failed;

      procedure Sever_Instance (Item : Rows.Row) is
      begin
         Sever (Config, "", Item);
      end Sever_Instance;
   begin
      if not Rows.Scan
        (Base, Rows.Instance_Table (Base), Sever_Instance'Access)
      then
         Table_Failed (Rows.Instance_Table (Base));
      end if;

      if not Stabbypossum_FS.Exists (User_Root) then
         return;
      end if;

      Stabbypossum_FS.Start_Search (Search, User_Root, "*", Filter);
      Search_Open := True;
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
         declare
            UID   : constant String := Ada.Directories.Simple_Name (Dir_Entry);
            Table : constant String := Rows.User_Table (Base, UID);

            procedure Sever_User (Item : Rows.Row) is
            begin
               Sever (Config, UID, Item);
            end Sever_User;
         begin
            if UID /= "." and then UID /= ".."
              and then not Rows.Scan (Base, Table, Sever_User'Access)
            then
               Table_Failed (Table);
            end if;
         end;
      end loop;
      Stabbypossum_FS.End_Search (Search);
      Search_Open := False;
   exception
      when others =>
         if Search_Open then
            Stabbypossum_FS.End_Search (Search);
         end if;
         Stabbypossum_Log.Error_XULF
           (Context => "remote-policy.follows",
            Event   => "run-failed",
            Reason  => "exception",
            File    => "src/activitypub/stabbypossum_remote_policy_follows.adb",
            Line    => 3,
            Extra   => Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "retry");
   end Run;

end Stabbypossum_Remote_Policy_Follows;
