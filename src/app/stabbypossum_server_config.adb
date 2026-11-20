with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Exceptions;

with Stabbypossum_FS;
with Stabbypossum_JSON_Boundary;
with Stabbypossum_JSON_Helpers;
with Stabbypossum_Log;

package body Stabbypossum_Server_Config is
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;

   function Strip_Trailing_Slash (Value : String) return String is
   begin
      if Value'Length > 1 and then Value (Value'Last) = '/' then
         return Value (Value'First .. Value'Last - 1);
      end if;

      return Value;
   end Strip_Trailing_Slash;

   function Active_Config_Path (Basedir : String) return String is
   begin
      if Ada.Environment_Variables.Exists ("STABBYPOSSUM_CONFIG") then
         return Ada.Environment_Variables.Value ("STABBYPOSSUM_CONFIG");
      end if;

      return Ada.Directories.Compose (Basedir, "server.json");
   end Active_Config_Path;

   function Active_Config_Root (Basedir : String) return String is
   begin
      return Ada.Directories.Containing_Directory
        (Active_Config_Path (Basedir));
   end Active_Config_Root;

   function Public_Profile_Path (Basedir : String) return String is
   begin
      return Ada.Directories.Compose (Basedir, "instance-profile.json");
   end Public_Profile_Path;

   function Read_Config_JSON
     (Root : String;
      Path : String) return Stabbypossum_JSON.Value
   is

      Config_Text : constant String :=
        Stabbypossum_FS.Read_Text_File_Under (Root, Path);
      Normalized_Config : Unbounded_String;
      Config_Check : constant Stabbypossum_JSON_Helpers.JSON_Check_Result :=
        Stabbypossum_JSON_Boundary.Roundtrip_Payload
          (Config_Text, Path, Normalized_Config);
   begin
      if not Stabbypossum_JSON_Helpers.JSON_Accepted (Config_Check) then
         Stabbypossum_Log.Error_XULF
           (Context => "config",
            Event   => "json-rejected",
            Reason  =>
              Stabbypossum_JSON_Helpers.JSON_Check_Status'Image
                (Config_Check.Status),
            File    => "src/app/stabbypossum_server_config.adb",
            Line    => 37,
            Extra   => Stabbypossum_Log.Field ("path", Path));
         raise Constraint_Error with "invalid server config JSON";
      end if;

      return Read (To_String (Normalized_Config));
   end Read_Config_JSON;

   function Load (Basedir : String) return Server_Config is

      Clean_Basedir : constant String := Strip_Trailing_Slash (Basedir);
      Config_Path   : constant String :=
        Active_Config_Path (Clean_Basedir);
      Config_Root   : constant String :=
        Active_Config_Root (Clean_Basedir);
      JSON          : constant Stabbypossum_JSON.Value :=
        Read_Config_JSON (Config_Root, Config_Path);
      Host          : constant String := String_Field (JSON, "host");
      Prefix        : constant String := String_Field (JSON, "prefix");
      Address       : constant String :=
        String_Field (JSON, "address", "127.0.0.1");
      Port          : constant Natural :=
        Natural_Field (JSON, "port", 8008);
      Protocol      : constant String :=
        String_Field (JSON, "protocol", "https");
      Baseurl       : constant String := Protocol & "://" & Host & Prefix;
      Title         : constant String := String_Field (JSON, "title");
      Short_Description : constant String :=
        String_Field (JSON, "short_description");
      Favicon_URL   : constant String := String_Field (JSON, "favicon_url");
      Admin_Email   : constant String := String_Field (JSON, "admin_email");
      Admin_Account : constant String := String_Field (JSON, "admin_account");
      VKey          : constant String := String_Field (JSON, "vkey");
      Debug         : constant Boolean :=
        Boolean_Field (JSON, "debug", False);
      Queue_Retry_Minutes : constant Natural :=
        Natural_Field (JSON, "queue_retry_minutes", 2);
      Queue_Retry_Max : constant Natural :=
        Natural_Field (JSON, "queue_retry_max", 16);
      Queue_Timeout : constant Natural :=
        Natural_Field (JSON, "queue_timeout", 6);
      Queue_Timeout_2 : constant Natural :=
        Natural_Field (JSON, "queue_timeout_2", 8);
      --  How long an instance may fail to answer before it is taken for
      --  dead and no longer called.
      Dead_Instance_Days : constant Natural :=
        Natural_Field (JSON, "dead_instance_days", 3);
      RSS_Hashtag_Poll_Hours : constant Natural :=
        Natural_Field (JSON, "rss_hashtag_poll_hours", 4);
      Max_Public_Entries : constant Natural :=
        Natural_Field (JSON, "max_public_entries", 20);
      Max_Poll_Options : constant Natural :=
        Natural_Field (JSON, "max_poll_options", 8);
      Max_Poll_Option_Length : constant Natural :=
        Natural_Field (JSON, "max_poll_option_length", 60);
      Timeline_Purge_Days : constant Natural :=
        Natural_Field (JSON, "timeline_purge_days", 120);
      Local_Purge_Days : constant Natural :=
        Natural_Field (JSON, "local_purge_days", 0);
      Spool_Terminal_Retention_Days : constant Natural :=
        Natural_Field (JSON, "spool_terminal_retention_days", 7);
      Spool_Terminal_Max_Items : constant Natural :=
        Natural_Field (JSON, "spool_terminal_max_items", 1024);
      Min_Account_Age : constant Natural :=
        Natural_Field (JSON, "min_account_age", 0);
      C2S_Derived_Idempotency : constant Boolean :=
        Boolean_Field (JSON, "c2s_derived_idempotency", True);
      Propagate_Local_Purge : constant Boolean :=
        Boolean_Field (JSON, "propagate_local_purge", False);
      Keep_Replied_Posts : constant Boolean :=
        Boolean_Field (JSON, "keep_replied_posts", False);
      Keep_Replied_Me : constant Boolean :=
        Boolean_Field (JSON, "keep_replied_me", False);
      Shared_Inboxes : constant Boolean :=
        Boolean_Field (JSON, "shared_inboxes", False);
      Purge_Static : constant Boolean :=
        Boolean_Field (JSON, "purge_static", False);
      Disable_Inbox_Collection : constant Boolean :=
        Boolean_Field (JSON, "disable_inbox_collection", False);
      Disable_EmojiReact : constant Boolean :=
        Boolean_Field (JSON, "disable_emojireact", False);
      Disable_Block_Notifications : constant Boolean :=
        Boolean_Field (JSON, "disable_block_notifications", False);
      Disable_Notify_Webhook : constant Boolean :=
        Boolean_Field (JSON, "disable_notify_webhook", False);
      Disable_Email_Notifications : constant Boolean :=
        Boolean_Field (JSON, "disable_email_notifications", False);
      SMTP_URL : constant String := String_Field (JSON, "smtp_url");
      SMTP_Username : constant String := String_Field (JSON, "smtp_username");
      SMTP_Password : constant String := String_Field (JSON, "smtp_password");
      HTTP_Headers : constant Stabbypossum_JSON.Value :=
        Object_Field (JSON, "http_headers");
   begin
      if Host = "" then
         raise Constraint_Error with "server.json missing host";
      end if;

      return
        (Basedir  => To_Unbounded_String (Clean_Basedir),
         Host     => To_Unbounded_String (Host),
         Prefix   => To_Unbounded_String (Prefix),
         Address  => To_Unbounded_String (Address),
         Port     => Port,
         Protocol => To_Unbounded_String (Protocol),
         Baseurl  => To_Unbounded_String (Baseurl),
         Title    => To_Unbounded_String (Title),
         Short_Description => To_Unbounded_String (Short_Description),
         Favicon_URL => To_Unbounded_String (Favicon_URL),
         Admin_Email => To_Unbounded_String (Admin_Email),
         Admin_Account => To_Unbounded_String (Admin_Account),
         VKey => To_Unbounded_String (VKey),
         Debug    => Debug,
         Queue_Retry_Minutes => Queue_Retry_Minutes,
         Queue_Retry_Max => Queue_Retry_Max,
         Queue_Timeout => Queue_Timeout,
         Queue_Timeout_2 => Queue_Timeout_2,
         Dead_Instance_Days => Dead_Instance_Days,
         RSS_Hashtag_Poll_Hours => RSS_Hashtag_Poll_Hours,
         Max_Public_Entries => Max_Public_Entries,
         Max_Poll_Options => Max_Poll_Options,
         Max_Poll_Option_Length => Max_Poll_Option_Length,
         Timeline_Purge_Days => Timeline_Purge_Days,
         Local_Purge_Days => Local_Purge_Days,
         Spool_Terminal_Retention_Days => Spool_Terminal_Retention_Days,
         Spool_Terminal_Max_Items => Spool_Terminal_Max_Items,
         C2S_Derived_Idempotency => C2S_Derived_Idempotency,
         Min_Account_Age => Min_Account_Age,
         Propagate_Local_Purge => Propagate_Local_Purge,
         Keep_Replied_Posts => Keep_Replied_Posts,
         Keep_Replied_Me => Keep_Replied_Me,
         Shared_Inboxes => Shared_Inboxes,
         Purge_Static => Purge_Static,
         Disable_Inbox_Collection => Disable_Inbox_Collection,
         Disable_EmojiReact => Disable_EmojiReact,
         Disable_Block_Notifications => Disable_Block_Notifications,
         Disable_Notify_Webhook => Disable_Notify_Webhook,
         Disable_Email_Notifications => Disable_Email_Notifications,
         SMTP_URL => To_Unbounded_String (SMTP_URL),
         SMTP_Username => To_Unbounded_String (SMTP_Username),
         SMTP_Password => To_Unbounded_String (SMTP_Password),
         HTTP_Headers => HTTP_Headers);
   end Load;

   function Load_Public_Profile (Config : Server_Config) return Public_Profile
   is

      Basedir     : constant String := To_String (Config.Basedir);
      Config_Path : constant String := Active_Config_Path (Basedir);
      Config_Root : constant String := Active_Config_Root (Basedir);
      Profile_Path : constant String := Public_Profile_Path (Basedir);
      Config_JSON : constant Stabbypossum_JSON.Value :=
        Read_Config_JSON (Config_Root, Config_Path);
      Default_About : constant String :=
        String_Field (Config_JSON, "about");
      Default_Email : constant String :=
        String_Field
          (Config_JSON, "admin_email", To_String (Config.Admin_Email));
      --  What the deployment says, and what it has always said when it
      --  said nothing: the instance's own name, at its own host.
      Default_From_Name : constant String :=
        String_Field
          (Config_JSON, "mail_from_name", "Stabbypossum");
      Default_From_Address : constant String :=
        String_Field (Config_JSON, "mail_from_address", "noreply");
      Default_From_Domain : constant String :=
        String_Field
          (Config_JSON, "mail_from_domain", To_String (Config.Host));
   begin
      if not Stabbypossum_FS.Exists_Under (Basedir, Profile_Path) then
         return
           (About             => To_Unbounded_String (Default_About),
            Admin_Email       => To_Unbounded_String (Default_Email),
            Mail_From_Name    => To_Unbounded_String (Default_From_Name),
            Mail_From_Address => To_Unbounded_String (Default_From_Address),
            Mail_From_Domain  => To_Unbounded_String (Default_From_Domain));
      end if;

      declare
         Profile_JSON : constant Stabbypossum_JSON.Value :=
           Read_Config_JSON (Basedir, Profile_Path);
      begin
         return
           (About =>
              To_Unbounded_String
                (String_Field (Profile_JSON, "about", Default_About)),
            Admin_Email =>
              To_Unbounded_String
                (String_Field
                   (Profile_JSON, "admin_email", Default_Email)),
            Mail_From_Name =>
              To_Unbounded_String
                (String_Field
                   (Profile_JSON, "mail_from_name", Default_From_Name)),
            Mail_From_Address =>
              To_Unbounded_String
                (String_Field
                   (Profile_JSON, "mail_from_address",
                    Default_From_Address)),
            Mail_From_Domain =>
              To_Unbounded_String
                (String_Field
                   (Profile_JSON, "mail_from_domain", Default_From_Domain)));
      end;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "config.public-profile",
            Event   => "load-failed",
            Reason  => "public-profile-source-read-exception",
            File    => "src/app/stabbypossum_server_config.adb",
            Line    => 213,
            Extra   =>
              Stabbypossum_Log.Field ("profile-path", Profile_Path)
              & Stabbypossum_Log.Field ("config-path", Config_Path)
              & Stabbypossum_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("action", "load-public-profile")
              & Stabbypossum_Log.Field ("retry", "false"));
         --  A profile we could not read is no profile.  Falling back to
         --  the deployment's own values keeps mail working on whatever
         --  server.json said rather than sending from nowhere.
         return
           (About             => Null_Unbounded_String,
            Admin_Email       => Config.Admin_Email,
            Mail_From_Name    => To_Unbounded_String ("Stabbypossum"),
            Mail_From_Address => To_Unbounded_String ("noreply"),
            Mail_From_Domain   => Config.Host);
   end Load_Public_Profile;

   --  The mirror of Save_Public_Profile: writes the sender and keeps
   --  the about text and contact address the other writer owns.
   function Authorized_Fetch_Path (Config : Server_Config) return String is
     (Ada.Directories.Compose (To_String (Config.Basedir), "authorized-fetch"));

   function Authorized_Fetch (Config : Server_Config) return Boolean is
   begin
      return Stabbypossum_FS.Exists (Authorized_Fetch_Path (Config));
   exception
      when others =>
         return False;
   end Authorized_Fetch;

   function Save_Authorized_Fetch
     (Config : Server_Config;
      On     : Boolean) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
   begin
      if On = Authorized_Fetch (Config) then
         return True;
      elsif On then
         return Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
           (Base, Authorized_Fetch_Path (Config), "on" & ASCII.LF);
      else
         return Stabbypossum_FS.Delete_File_Under
           (Base, Authorized_Fetch_Path (Config));
      end if;
   exception
      when others =>
         return False;
   end Save_Authorized_Fetch;

   function Save_Mail_Sender
     (Config  : Server_Config;
      Name    : String;
      Mailbox : String;
      Domain  : String) return Boolean
   is
      Held : constant Public_Profile := Load_Public_Profile (Config);
      Basedir : constant String := To_String (Config.Basedir);
      Path    : constant String := Public_Profile_Path (Basedir);
      Saved   : Boolean := False;
      Locked  : Boolean := False;
   begin
      Locked := Stabbypossum_FS.Try_Acquire (Path, "save-mail-sender");
      if not Locked then
         return False;
      end if;

      declare
         JSON : constant Stabbypossum_JSON.Value :=
           With_Field
             (With_Field
                (With_Field
                   (With_Field
                      (With_Field
                         (Create_Object, "about",
                          Create (To_String (Held.About))),
                       "admin_email",
                       Create (To_String (Held.Admin_Email))),
                    "mail_from_name", Create (Name)),
                 "mail_from_address", Create (Mailbox)),
              "mail_from_domain", Create (Domain));
         Payload : Unbounded_String;
         Check : constant Stabbypossum_JSON_Helpers.JSON_Check_Result :=
           Stabbypossum_JSON_Boundary.Marshal_Object (JSON, Payload);
      begin
         Saved :=
           Stabbypossum_JSON_Helpers.JSON_Accepted (Check)
             and then Stabbypossum_FS.Write_Exact_Text_File_Under
               (Basedir, Path, To_String (Payload));
      end;

      Stabbypossum_FS.Release (Path);
      Locked := False;
      return Saved;
   exception
      when others =>
         if Locked then
            Stabbypossum_FS.Release (Path);
         end if;
         return False;
   end Save_Mail_Sender;

   function Save_Public_Profile
     (Config      : Server_Config;
      About       : String;
      Admin_Email : String) return Boolean
   is

      Basedir : constant String := To_String (Config.Basedir);
      Path    : constant String := Public_Profile_Path (Basedir);
      Locked  : Boolean := False;
      Saved   : Boolean := False;
   begin
      Locked := Stabbypossum_FS.Try_Acquire (Path, "save-public-instance-profile");
      if not Locked then
         Stabbypossum_Log.Error_XULF
           (Context => "config.public-profile",
            Event   => "save-failed",
            Reason  => "filesystem-mutation-lock-unavailable",
            File    => "src/app/stabbypossum_server_config.adb",
            Line    => 245,
            Extra   =>
              Stabbypossum_Log.Field ("profile-path", Path)
              & Stabbypossum_Log.Field ("action", "save-public-profile")
              & Stabbypossum_Log.Field ("retry", "false"));
         return False;
      end if;

      declare
         Held : constant Public_Profile := Load_Public_Profile (Config);
         JSON : constant Stabbypossum_JSON.Value :=
           With_Field
             (With_Field
                (With_Field
                   (With_Field
                      (With_Field (Create_Object, "about", Create (About)),
                       "admin_email", Create (Admin_Email)),
                    "mail_from_name",
                    Create (To_String (Held.Mail_From_Name))),
                 "mail_from_address",
                 Create (To_String (Held.Mail_From_Address))),
              "mail_from_domain",
              Create (To_String (Held.Mail_From_Domain)));
         Payload : Unbounded_String;
         Check : constant Stabbypossum_JSON_Helpers.JSON_Check_Result :=
           Stabbypossum_JSON_Boundary.Marshal_Object (JSON, Payload);
      begin
         Saved :=
           Stabbypossum_JSON_Helpers.JSON_Accepted (Check)
             and then Stabbypossum_FS.Write_Exact_Text_File_Under
               (Basedir, Path, To_String (Payload));
      end;

      Stabbypossum_FS.Release (Path);
      Locked := False;
      if not Saved then
         Stabbypossum_Log.Error_XULF
           (Context => "config.public-profile",
            Event   => "save-failed",
            Reason  => "public-profile-overlay-write-failed",
            File    => "src/app/stabbypossum_server_config.adb",
            Line    => 268,
            Extra   =>
              Stabbypossum_Log.Field ("profile-path", Path)
              & Stabbypossum_Log.Field ("action", "save-public-profile")
              & Stabbypossum_Log.Field ("retry", "false"));
      end if;
      return Saved;
   exception
      when Error : others =>
         if Locked then
            Stabbypossum_FS.Release (Path);
         end if;
         Stabbypossum_Log.Error_XULF
           (Context => "config.public-profile",
            Event   => "save-failed",
            Reason  => "public-profile-overlay-write-exception",
            File    => "src/app/stabbypossum_server_config.adb",
            Line    => 284,
            Extra   =>
              Stabbypossum_Log.Field ("profile-path", Path)
              & Stabbypossum_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("action", "save-public-profile")
              & Stabbypossum_Log.Field ("retry", "false"));
         return False;
   end Save_Public_Profile;
end Stabbypossum_Server_Config;
