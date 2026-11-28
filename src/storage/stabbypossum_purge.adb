with Ada.Directories;
with Ada.Exceptions;

with Stabbypossum_Block_Rules;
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
      Author : String;
      UID    : String) return Boolean
   is
      Base  : constant String := To_String (Config.Basedir);
      Host  : constant String := Stabbypossum_Storage.Instance_Hostname (Author);
      Admin : constant String := To_String (Config.Admin_Account);
      Item  : Rows.Row;

      --  The row on Author in Owner's table carries Purge.
      function In_Table (Owner : String) return Boolean is
      begin
         if Owner = "" then
            return False;
         end if;
         declare
            Home : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose (Base, "user"), Owner);
            Row  : Rows.Row;
         begin
            return Rows.Active
                (Home, Ada.Directories.Compose (Home, "policy"), Author, Row)
              and then Row.Purge;
         end;
      end In_Table;
   begin
      if Author = "" or else Base = "" then
         return False;
      end if;
      return Stabbypossum_Block_Rules.Purge_Holds
        (Instance_Row =>
           Host /= ""
           and then Rows.Active (Base, Rows.Instance_Table (Base), Host, Item)
           and then Item.Purge,
         Admin_Row    => In_Table (Admin),
         Own_Row      => UID /= Admin and then In_Table (UID),
         Has_Reader   => UID /= "");
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "purge",
            Event   => "covers-failed",
            Reason  => "exception",
            File    => "src/storage/stabbypossum_purge.adb",
            Line    => 1,
            Site    => "xulf-2e7d5b90-6c14-4f3a-9a82-1d4f7e0b6c35",
            Extra   =>
              Stabbypossum_Log.Field ("author", Author)
              & Stabbypossum_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "next-message"),
            Required_Fields => "author,exception,retry");
         return False;
   end Covers;

   function For_Everybody
     (Config : Stabbypossum_Server_Config.Server_Config;
      Item   : Target) return Boolean is
     (Item.Instance
      or else Stabbypossum_Instance_Health_Helpers.Is_Instance_Admin
        (To_String (Item.UID), To_String (Config.Admin_Account)));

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
