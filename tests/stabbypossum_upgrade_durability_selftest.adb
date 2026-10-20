with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_FS;
with Stabbypossum_FS_Test_Hooks;
with Stabbypossum_Log;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

procedure Stabbypossum_Upgrade_Durability_Selftest is
   use type Stabbypossum_FS_Test_Hooks.Fault_Point;
   Root : constant String := Ada.Command_Line.Argument (1);

   procedure Exercise
     (Follower : Boolean;
      Fault : Stabbypossum_FS_Test_Hooks.Fault_Point)
   is
      Fail_Sync : constant Boolean := Fault /= Stabbypossum_FS_Test_Hooks.No_Fault;
      Label : constant String :=
        (if Follower then "follower" else "timeline")
        & "-" & Fault'Image;
      Base : constant String := Ada.Directories.Compose (Root, Label);
      Config : Stabbypossum_Server_Config.Server_Config;
      Error : Unbounded_String;
      Password : Unbounded_String;
      Server_Path : constant String := Ada.Directories.Compose (Base, "server.json");
      User_Root : constant String := Base & "/user/alice";
      Source : constant String := User_Root
        & (if Follower then "/followers/old-follow.json" else "/local/old-note.json");
      Original : constant String :=
        (if Follower then
           "{""type"":""Follow"",""actor"":""https://remote.example/alice""}"
         else
           "{""type"":""Note"",""id"":""https://upgrade.example/alice/p/old"
           & """,""attributedTo"":""https://upgrade.example/alice"",""_snac"":{}}"
        );
      Settings : Stabbypossum_JSON.Value;
   begin
      pragma Assert (Stabbypossum_Storage.Initialize_Server
        (Base, "127.0.0.1", 8123, "upgrade.example", "", ""));
      Config := Stabbypossum_Server_Config.Load (Base);
      pragma Assert (Stabbypossum_Storage.Create_User (Config, "alice", Password));
      pragma Assert (Stabbypossum_Storage.Bootstrap_Signing_Keystore (Base, Error));
      Settings := Read (Stabbypossum_FS.Read_Text_File_Under (Base, Server_Path));
      Stabbypossum_JSON.Set_Field (Settings, "layout", Long_Float'(if Follower then 2.4 else 2.5));
      pragma Assert (Stabbypossum_FS.Write_Exact_Text_File_Under
        (Base, Server_Path, Write (Settings), True));
      pragma Assert (Stabbypossum_FS.Write_Exact_Text_File_Under
        (Base, Source, Original, True));
      if Fail_Sync then
         Stabbypossum_FS_Test_Hooks.Arm (Fault, 1);
      end if;
      pragma Assert (Stabbypossum_Storage.Upgrade_Server (Base, Error));
      Stabbypossum_FS_Test_Hooks.Reset;
      if Fail_Sync then
         pragma Assert
           (Stabbypossum_FS.Read_Text_File_Under (Base, Source) = Original);
      else
         pragma Assert (not Stabbypossum_FS.Exists_Under (Base, Source));
      end if;
      Ada.Text_IO.Put_Line (Label & ": PASS");
   end Exercise;
begin
   Stabbypossum_Log.Initialize (False);
   for Fault in Stabbypossum_FS_Test_Hooks.Fault_Point loop
      if Fault in Stabbypossum_FS_Test_Hooks.No_Fault
        | Stabbypossum_FS_Test_Hooks.Before_File_Sync
        | Stabbypossum_FS_Test_Hooks.After_File_Sync
        | Stabbypossum_FS_Test_Hooks.Before_Directory_Sync
        | Stabbypossum_FS_Test_Hooks.After_Directory_Sync
      then
         Exercise (Follower => True, Fault => Fault);
         Exercise (Follower => False, Fault => Fault);
      end if;
   end loop;
   Ada.Text_IO.Put_Line ("upgrade durability selftest: PASS");
end Stabbypossum_Upgrade_Durability_Selftest;
