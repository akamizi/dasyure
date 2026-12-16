with Ada.Directories;
with Ada.Strings.Unbounded;

with GNAT.SHA256;

with Dasyure_FS;
with Dasyure_Log;
with Dasyure_Unpredictable_Token;

package body Dasyure_Keystore is

   Master_Key_File_Name : constant String := ".keystore-master";
   Master_Key_Hex_Length : constant := 64; -- 32 bytes of entropy

   function Master_Key_Path
     (Config : Dasyure_Server_Config.Server_Config) return String
   is
      Base : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Basedir);
   begin
      return Ada.Directories.Compose (Base, Master_Key_File_Name);
   end Master_Key_Path;

   function Ensure_Master_Key
     (Config : Dasyure_Server_Config.Server_Config) return Boolean
   is
      Base : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Basedir);
      Path : constant String := Master_Key_Path (Config);
   begin
      if Dasyure_FS.Exists_Under (Base, Path) then
         return True;
      end if;

      if Dasyure_FS.Write_Secret_File_Under
        (Base, Path,
         Dasyure_Unpredictable_Token.Random_Hex (Master_Key_Hex_Length),
         Overwrite => False)
      then
         Dasyure_Log.Info_XULF
           (Context => "keystore.master",
            Event   => "create",
            Reason  => "master-key-created",
            File    => "src/security/dasyure_keystore.adb",
            Line    => 40,
            Site    => "xulf-5970f3bc-5c86-4a85-a71f-11fd890804a1");
         return True;
      end if;

      -- The write can fail either because a concurrent caller created the
      -- file first (harmless -- a key now exists) or because of a real
      -- I/O failure (the file still won't exist). Distinguish by re-
      -- checking rather than trusting the write's own False.
      declare
         Exists_Now : constant Boolean := Dasyure_FS.Exists_Under (Base, Path);
      begin
         if not Exists_Now then
            Dasyure_Log.Error_XULF
              (Context => "keystore.master",
               Event   => "create",
               Reason  => "master-key-write-failed",
               File    => "src/security/dasyure_keystore.adb",
               Line    => 60,
               Site    => "xulf-1e23059a-be70-40a3-a6c7-62142c9836d0");
         end if;
         return Exists_Now;
      end;
   end Ensure_Master_Key;

   function Read_Master_Key
     (Config : Dasyure_Server_Config.Server_Config) return String
   is
      Base : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Basedir);
      Path : constant String := Master_Key_Path (Config);
   begin
      if not Dasyure_FS.Exists_Under (Base, Path) then
         return "";
      end if;
      return Dasyure_FS.Read_Text_File_Under (Base, Path);
   exception
      when others =>
         return "";
   end Read_Master_Key;

   function User_Wallet_Password
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String
   is
      Master_Key : constant String := Read_Master_Key (Config);
   begin
      if Master_Key = "" then
         Dasyure_Log.Error_XULF
           (Context => "keystore.wallet",
            Event   => "derive",
            Reason  => "master-key-unavailable",
            File    => "src/security/dasyure_keystore.adb",
            Line    => 93,
            Site    => "xulf-187454d2-d8b2-4884-8b83-55723d16484d",
            Extra   => Dasyure_Log.Field ("uid", UID));
         return "";
      end if;

      declare
         Ctx : GNAT.SHA256.Context :=
           GNAT.SHA256.HMAC_Initial_Context (Key => Master_Key);
      begin
         GNAT.SHA256.Update (Ctx, UID);
         return GNAT.SHA256.Digest (Ctx);
      end;
   end User_Wallet_Password;

end Dasyure_Keystore;
