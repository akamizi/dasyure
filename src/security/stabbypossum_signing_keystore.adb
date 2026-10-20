with Ada.Strings.Unbounded;

with Stabbypossum_Keystore;
with Stabbypossum_Keystore_IO;
with Stabbypossum_Log;

package body Stabbypossum_Signing_Keystore is
   function Base
     (Config : Stabbypossum_Server_Config.Server_Config) return String is
   begin
      return Ada.Strings.Unbounded.To_String (Config.Basedir);
   end Base;

   function Password
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return String is
   begin
      return Stabbypossum_Keystore.User_Wallet_Password (Config, UID);
   end Password;

   function Wallet_Exists
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return Boolean is
   begin
      return Stabbypossum_Keystore_IO.Exists (Base (Config), UID);
   end Wallet_Exists;

   function Create_Wallet
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Secret : String) return Boolean
   is
      Created : Boolean := False;
   begin
      if Secret = ""
        or else not Stabbypossum_Keystore_IO.Create
          (Base (Config), UID, Password (Config, UID))
      then
         return False;
      end if;
      Created := True;

      if not Stabbypossum_Keystore_IO.Add_Key_Value
        (Base      => Base (Config),
         Wallet_ID => UID,
         Password  => Password (Config, UID),
         Key       => "secret",
         Value     => Secret)
      then
         declare
            Removed : constant Boolean :=
              Stabbypossum_Keystore_IO.Delete (Base (Config), UID);
            pragma Unreferenced (Removed);
         begin
            null;
         end;
         return False;
      end if;

      Stabbypossum_Log.Info_XULF
        (Context => "keystore.signing",
         Event   => "create",
         Reason  => "wallet-created",
         File    => "src/security/stabbypossum_signing_keystore.adb",
         Line    => 1,
         Site    => "xulf-f23ea183-2844-4136-adf2-b4cc2ef5aec8",
         Extra   =>
           Stabbypossum_Log.Field ("uid", UID)
           & Stabbypossum_Log.Field
             ("created", "true")
           & Stabbypossum_Log.Field ("secret-logged", "false"));
      return True;
   exception
      when others =>
         if Created then
            declare
               Removed : constant Boolean :=
                 Stabbypossum_Keystore_IO.Delete (Base (Config), UID);
               pragma Unreferenced (Removed);
            begin
               null;
            end;
         end if;
         Stabbypossum_Log.Error_XULF
           (Context => "keystore.signing",
            Event   => "create",
            Reason  => "wallet-create-failed",
            File    => "src/security/stabbypossum_signing_keystore.adb",
            Line    => 1,
            Site    => "xulf-4d7b6bb2-0e80-47ae-8518-ac2c0bbd8c28",
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("secret-logged", "false"));
         return False;
   end Create_Wallet;

   function Verify_Wallet
     (Config          : Stabbypossum_Server_Config.Server_Config;
      UID             : String;
      Expected_Secret : String) return Boolean
   is
   begin
      return Expected_Secret /= ""
        and then Stabbypossum_Keystore_IO.Read_Key_Value
          (Base      => Base (Config),
           Wallet_ID => UID,
           Password  => Password (Config, UID),
           Key       => "secret") = Expected_Secret;
   exception
      when others =>
         return False;
   end Verify_Wallet;

   function Replace_Wallet
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Secret : String) return Boolean
   is
   begin
      if Wallet_Exists (Config, UID)
        and then not Stabbypossum_Keystore_IO.Delete (Base (Config), UID)
      then
         return False;
      end if;

      if Create_Wallet (Config, UID, Secret) then
         return True;
      end if;

      Stabbypossum_Log.Error_XULF
        (Context => "keystore.signing",
         Event   => "replace",
         Reason  => "wallet-replace-failed",
         File    => "src/security/stabbypossum_signing_keystore.adb",
         Line    => 1,
         Site    => "xulf-4b2cbfa7-8715-4bed-b5dd-9892a2178a09",
         Extra   =>
           Stabbypossum_Log.Field ("uid", UID)
           & Stabbypossum_Log.Field ("secret-logged", "false"));
      return False;
   exception
      when others =>
         return False;
   end Replace_Wallet;

   function Secret_Key
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return String
   is
   begin
      if not Wallet_Exists (Config, UID) then
         Stabbypossum_Log.Error_XULF
           (Context => "keystore.signing",
            Event   => "unlock",
            Reason  => "wallet-missing",
            File    => "src/security/stabbypossum_signing_keystore.adb",
            Line    => 1,
            Site    => "xulf-b233805c-2ce7-4fe3-9e55-6e225178d9b5",
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("secret-logged", "false"));
         return "";
      end if;

      return Stabbypossum_Keystore_IO.Read_Key_Value
        (Base      => Base (Config),
         Wallet_ID => UID,
         Password  => Password (Config, UID),
         Key       => "secret");
   exception
      when others =>
         Stabbypossum_Log.Error_XULF
           (Context => "keystore.signing",
            Event   => "read",
            Reason  => "wallet-read-failed",
            File    => "src/security/stabbypossum_signing_keystore.adb",
            Line    => 1,
            Site    => "xulf-b966e87a-23bb-48d7-a327-f43cdf345db4",
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("secret-logged", "false"));
         return "";
   end Secret_Key;
end Stabbypossum_Signing_Keystore;
