with Ada.Command_Line;
with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_JSON;
with GNAT.MD5;

with Stabbypossum_Email_Delivery;
with Stabbypossum_Server_Config;

procedure Stabbypossum_Email_Delivery_Selftest is
   use Ada.Strings.Unbounded;
   use type Stabbypossum_Email_Delivery.Delivery_Result;

   Config : Stabbypossum_Server_Config.Server_Config := (others => <>);
   Mailinfo : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Read
     ("{""from"":""sender@example.test"",""to"":""recipient@example.test"","
      & """body"":""test body""}");
   Missing_Base : constant String :=
     "/tmp/stabbypossum-email-disabled-"
     & GNAT.MD5.Digest
         (Ada.Calendar.Formatting.Image
            (Date                  => Ada.Calendar.Clock,
             Include_Time_Fraction => True,
             Time_Zone             => 0));
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;
begin
   Config.Basedir := To_Unbounded_String (Missing_Base);
   Config.Disable_Email_Notifications := False;

   Check (not Stabbypossum_Email_Delivery.Enabled (Config),
          "empty SMTP URL disables delivery");
   Check (Stabbypossum_Email_Delivery.Send (Config, Mailinfo) =
            Stabbypossum_Email_Delivery.Skipped,
          "empty SMTP URL is terminal skipped");
   Check (not Ada.Directories.Exists (Missing_Base),
          "disabled delivery creates no filesystem state");

   Config.SMTP_URL := To_Unbounded_String ("   ");
   Check (not Stabbypossum_Email_Delivery.Enabled (Config),
          "whitespace SMTP URL disables delivery");
   Check (Stabbypossum_Email_Delivery.Send (Config, Mailinfo) =
            Stabbypossum_Email_Delivery.Skipped,
          "whitespace SMTP URL is terminal skipped");
   Check (not Ada.Directories.Exists (Missing_Base),
          "whitespace URL creates no filesystem state");

   Config.SMTP_URL := To_Unbounded_String ("smtp://mail.example.test");
   Config.Disable_Email_Notifications := True;
   Check (not Stabbypossum_Email_Delivery.Enabled (Config),
          "explicit disable overrides configured SMTP");
   Check (Stabbypossum_Email_Delivery.Send (Config, Mailinfo) =
            Stabbypossum_Email_Delivery.Skipped,
          "explicit disable is terminal skipped");
   Check (not Ada.Directories.Exists (Missing_Base),
          "explicit disable creates no filesystem state");

   Config.Disable_Email_Notifications := False;
   Check (Stabbypossum_Email_Delivery.Enabled (Config),
          "configured SMTP enables delivery");

   Ada.Command_Line.Set_Exit_Status
     (if Failures = 0
      then Ada.Command_Line.Success
      else Ada.Command_Line.Failure);
end Stabbypossum_Email_Delivery_Selftest;
