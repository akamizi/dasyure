with Ada.Directories;

with Stabbypossum_FS;
with Stabbypossum_Instance_Health_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Storage;

package body Stabbypossum_Purge is

   use Ada.Strings.Unbounded;

   package Rows renames Stabbypossum_Remote_Policy_Rows;

   function Covers
     (Config : Stabbypossum_Server_Config.Server_Config;
      Author : String) return Boolean
   is
      Base  : constant String := To_String (Config.Basedir);
      Host  : constant String := Stabbypossum_Storage.Instance_Hostname (Author);
      Item  : Rows.Row;
      Found : Boolean := False;

      procedure Visit (Path : String) is
         Row : Rows.Row;
      begin
         if not Found
           and then Stabbypossum_FS.Exists
             (Ada.Directories.Compose (Path, "user.json"))
           and then Rows.Active
             (Path, Ada.Directories.Compose (Path, "policy"), Author, Row)
           and then Row.Purge
         then
            Found := True;
         end if;
      end Visit;
   begin
      if Author = "" or else Base = "" then
         return False;
      elsif Host /= ""
        and then Rows.Active (Base, Rows.Instance_Table (Base), Host, Item)
        and then Item.Purge
      then
         return True;
      end if;

      --  A table that cannot be read leaves the author as the others
      --  do; the rows that could be read still count.
      declare
         Scanned : constant Boolean :=
           Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
             (Ada.Directories.Compose (Base, "user"), Visit'Access);
         pragma Unreferenced (Scanned);
      begin
         return Found;
      end;
   exception
      when others =>
         return Found;
   end Covers;

   function Covers (Item : Target; Author : String) return Boolean is
     (Author /= ""
      and then
        (if Item.Instance
         then Stabbypossum_Storage.Instance_Hostname (Author)
              = To_String (Item.Name)
         else Author = To_String (Item.Name)));

   function Needle (Item : Target) return String is
     (if Item.Instance then "//" & To_String (Item.Name)
      else To_String (Item.Name));

   function Targets
     (Config       : Stabbypossum_Server_Config.Server_Config;
      Pending_Only : Boolean;
      Admin_Only   : Boolean := False) return Target_Vectors.Vector
   is
      Base   : constant String := To_String (Config.Basedir);
      Result : Target_Vectors.Vector;
      Owner  : Unbounded_String;
      In_Instance : Boolean := True;

      procedure Visit (Item : Rows.Row) is
      begin
         if Item.Purge and then not Item.Resurrected
           and then (not Pending_Only or else Item.Purged = 0)
         then
            Result.Append (Target'(In_Instance, Item.Target, Owner));
         end if;
      end Visit;

      procedure Unreadable (Reason : String; UID : String) is
      begin
         Stabbypossum_Log.Error_XULF
           (Context => "purge",
            Event   => "table-unreadable",
            Reason  => Reason,
            File    => "src/storage/stabbypossum_purge.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", (if UID = "" then "n/a" else UID))
              & Stabbypossum_Log.Field ("retry", "next-run"),
            Required_Fields => "uid,retry");
      end Unreadable;

      procedure One (UID : String) is
         User : Stabbypossum_Storage.User;
      begin
         if Admin_Only
           and then not Stabbypossum_Instance_Health_Helpers.Is_Instance_Admin
             (UID, To_String (Config.Admin_Account))
         then
            return;
         elsif Stabbypossum_Storage.Open_User (Config, UID, User) then
            Owner := To_Unbounded_String (UID);
            if not Rows.Scan
              (To_String (User.Basedir),
               Ada.Directories.Compose (To_String (User.Basedir), "policy"),
               Visit'Access)
            then
               Unreadable ("user-table-incomplete", UID);
            end if;
         end if;
      end One;
   begin
      if not Rows.Scan (Base, Rows.Instance_Table (Base), Visit'Access) then
         Unreadable ("instance-table-incomplete", "");
      end if;
      In_Instance := False;
      Stabbypossum_Storage.For_Each_Local_User (Config, One'Access);
      return Result;
   end Targets;

end Stabbypossum_Purge;
