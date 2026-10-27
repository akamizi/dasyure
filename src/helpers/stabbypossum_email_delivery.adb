with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;
with GNAT.OS_Lib;

with Stabbypossum_FS;
with Stabbypossum_Log;

package body Stabbypossum_Email_Delivery is
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;

   function Enabled
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
      SMTP_URL : constant String :=
        Ada.Strings.Fixed.Trim (To_String (Config.SMTP_URL), Ada.Strings.Both);
   begin
      return not Config.Disable_Email_Notifications and then SMTP_URL /= "";
   end Enabled;

   function Send
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Mailinfo : Stabbypossum_JSON.Value) return Delivery_Result
   is
      use GNAT.OS_Lib;

      procedure Free_Arguments (Args : in out Argument_List) is
      begin
         for Index in Args'Range loop
            Free (Args (Index));
         end loop;
      end Free_Arguments;
   begin
      --  Keep this gate before deriving paths or creating temporary files.
      if not Enabled (Config) then
         return Skipped;
      end if;

      declare
         SMTP_URL : constant String :=
           Ada.Strings.Fixed.Trim
             (To_String (Config.SMTP_URL), Ada.Strings.Both);
         SMTP_Username : constant String := To_String (Config.SMTP_Username);
         SMTP_Password : constant String := To_String (Config.SMTP_Password);
         From : constant String := String_Field (Mailinfo, "from");
         Recipient : constant String := String_Field (Mailinfo, "to");
         Mail_Body : constant String := String_Field (Mailinfo, "body");
         Temp_Root : constant String :=
           Ada.Directories.Compose (To_String (Config.Basedir), "tmp");
         Temp : constant String :=
           Ada.Directories.Compose
             (Temp_Root,
              "email-"
              & GNAT.MD5.Digest
                  (Ada.Calendar.Formatting.Image
                     (Date                  => Ada.Calendar.Clock,
                      Include_Time_Fraction => True,
                      Time_Zone             => 0)
                   & From & Recipient & Mail_Body)
              & ".txt");
         --  curl reads the credentials from here instead of from
         --  its command line, where anyone with a shell on the
         --  machine could read them out of "ps".
         Secret_File : constant String := Temp & ".curl";
         Status : Integer := 1;

         procedure Remove_Temporary is
            Ignored : Boolean;
         begin
            Ignored := Stabbypossum_FS.Delete_File_Under (Temp_Root, Temp);
            Ignored :=
              Stabbypossum_FS.Delete_File_Under (Temp_Root, Secret_File);
         exception
            when Error : others =>
               Stabbypossum_Log.Error_XULF
                 (Context => "email.delivery",
                  Event   => "temp-delete-failed",
                  Reason  => "email-temp-delete-exception",
                  File    => "src/helpers/stabbypossum_email_delivery.adb",
                  Line    => 1,
                  Site    => "xulf-11b86dc8-cd7e-46a5-b50d-312df16ee2e9",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "delete-email-temp")
                    & Stabbypossum_Log.Field ("path", Temp)
                    & Stabbypossum_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,path,exception,retry");
         end Remove_Temporary;
      begin
         if Mail_Body = ""
           or else not Stabbypossum_FS.Write_Secret_File_Under
             (Temp_Root, Temp, Mail_Body & ASCII.LF)
         then
            return Failed;
         end if;

         if SMTP_Username /= "" or else SMTP_Password /= "" then
            declare
               Userpass : constant String :=
                 SMTP_Username & ":" & SMTP_Password;
               Args : Argument_List (1 .. 16) := [others => null];
            begin
               if not Stabbypossum_FS.Write_Secret_File_Under
                 (Temp_Root, Secret_File,
                  "user = " & """" & Userpass & """" & ASCII.LF)
               then
                  Remove_Temporary;
                  return Failed;
               end if;

               --  Populate inside the handled sequence so a partial
               --  allocation is also reclaimed if Storage_Error is raised.
               Args (1) := new String'("--url");
               Args (2) := new String'(SMTP_URL);
               Args (3) := new String'("--mail-from");
               Args (4) := new String'(From);
               Args (5) := new String'("--mail-rcpt");
               Args (6) := new String'(Recipient);
               Args (7) := new String'("--upload-file");
               Args (8) := new String'(Temp);
               Args (9) := new String'("--config");
               Args (10) := new String'(Secret_File);
               Args (11) := new String'("--silent");
               Args (12) := new String'("--show-error");
               Args (13) := new String'("--connect-timeout");
               Args (14) := new String'("10");
               Args (15) := new String'("--max-time");
               Args (16) := new String'("30");
               Status := Spawn ("/usr/bin/curl", Args);
               Free_Arguments (Args);
            exception
               when others =>
                  Free_Arguments (Args);
                  raise;
            end;
         else
            declare
               Args : Argument_List (1 .. 14) := [others => null];
            begin
               Args (1) := new String'("--url");
               Args (2) := new String'(SMTP_URL);
               Args (3) := new String'("--mail-from");
               Args (4) := new String'(From);
               Args (5) := new String'("--mail-rcpt");
               Args (6) := new String'(Recipient);
               Args (7) := new String'("--upload-file");
               Args (8) := new String'(Temp);
               Args (9) := new String'("--silent");
               Args (10) := new String'("--show-error");
               Args (11) := new String'("--connect-timeout");
               Args (12) := new String'("10");
               Args (13) := new String'("--max-time");
               Args (14) := new String'("30");
               Status := Spawn ("/usr/bin/curl", Args);
               Free_Arguments (Args);
            exception
               when others =>
                  Free_Arguments (Args);
                  raise;
            end;
         end if;

         Remove_Temporary;
         return (if Status = 0 then Sent else Failed);
      exception
         when Error : others =>
            Remove_Temporary;
            Stabbypossum_Log.Error_XULF
              (Context => "email.delivery",
               Event   => "send-failed",
               Reason  => "smtp-delivery-exception",
               File    => "src/helpers/stabbypossum_email_delivery.adb",
               Line    => 1,
               Site    => "xulf-7058e6d0-55c7-481c-9105-e778192a358b",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "send-email")
                 & Stabbypossum_Log.Field
                   ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "action,exception,retry");
            return Failed;
      end;
   end Send;
end Stabbypossum_Email_Delivery;
