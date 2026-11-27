--  The purge keeps an object it cannot prove unused, and asks every user
--  folder.  A folder with no account and no timeline is not a user and
--  must not keep every object alive; a real user that cannot be opened
--  still does.  And the creation that left such a folder: a buried name
--  is refused before anything is written.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;

with Stabbypossum_FS;
with Stabbypossum_JSON;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

procedure Stabbypossum_Purge_Skeleton_Selftest is

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   procedure Put (Path, Text : String) is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Put (File, Text);
      Ada.Text_IO.Close (File);
   end Put;

   Root : constant String := Ada.Command_Line.Argument (1);
   ID   : constant String := "https://remote.example/objects/gone";
   MD5  : constant String := GNAT.MD5.Digest (ID);
   Config : Stabbypossum_Server_Config.Server_Config;
begin
   Config.Basedir := To_Unbounded_String (Root);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Put (Root & "/object/" & MD5 & ".json",
        "{""id"":""" & ID & """,""type"":""Note""}");

   --  The skeleton an interrupted account creation leaves behind.
   Ada.Directories.Create_Path (Root & "/user/ghost/followers");
   Ada.Directories.Create_Path (Root & "/user/ghost/public");
   Ada.Directories.Create_Path (Root & "/user/ghost/private");
   Ada.Directories.Create_Path (Root & "/user/ghost/static");
   Check (not Stabbypossum_Storage.Object_MD5_Referenced (Config, MD5),
          "a skeleton folder keeps nothing alive");

   --  A real account whose file cannot be read: nothing can be proven.
   Put (Root & "/user/real/user.json", "{ not json");
   Check (Stabbypossum_Storage.Object_MD5_Referenced (Config, MD5),
          "an unreadable real user keeps the object");

   --  A cached webfinger answer has no id and no timeline holds it.
   declare
      WF_MD5 : constant String := GNAT.MD5.Digest ("webfinger:someone@remote.example");
   begin
      Put (Root & "/object/" & WF_MD5 & ".json",
           "{""subject"":""acct:someone@remote.example"",""links"":[]}");
      Check (not Stabbypossum_Storage.Object_MD5_Referenced (Config, WF_MD5),
             "a cached webfinger answer can be purged");
   end;

   --  The name of a deleted user is never handed out again, and asking
   --  for it leaves no folder behind.
   Put (Root & "/grave/" & GNAT.MD5.Digest ("buried"), "buried" & ASCII.LF);
   declare
      Password : Stabbypossum_Storage.Text;
   begin
      Check (not Stabbypossum_Storage.Create_User (Config, "buried", Password),
             "a buried name is refused");
      Check (not Ada.Directories.Exists (Root & "/user/buried"),
             "a refused creation leaves no folder");
   end;

   --  The key files an older release left when killed while making a
   --  key pair go at start; what else is in the folder stays.
   Put (Root & "/user/real/key.secret.tmp", "-----BEGIN PRIVATE KEY-----");
   Put (Root & "/user/real/key.public.tmp", "-----BEGIN PUBLIC KEY-----");
   Put (Root & "/user/ghost/key.secret.tmp", "-----BEGIN PRIVATE KEY-----");
   Stabbypossum_Storage.Remove_Left_Key_Files (Config);
   Check (not Ada.Directories.Exists (Root & "/user/real/key.secret.tmp")
          and then not Ada.Directories.Exists (Root & "/user/real/key.public.tmp")
          and then not Ada.Directories.Exists (Root & "/user/ghost/key.secret.tmp"),
          "left key files are removed");
   Check (Ada.Directories.Exists (Root & "/user/real/user.json"),
          "the rest of the folder stays");

   --  The settings of the notification channels that are gone are erased
   --  at start; every other field, and the file, stays.
   Put (Root & "/user/carol/user.json",
        "{""uid"":""carol"",""email"":""carol@example.test"","
        & """notify_webhook"":""https://hook.example/x"","
        & """ntfy_server"":""https://ntfy.example/t"",""ntfy_token"":""tk"","
        & """telegram_bot"":""bot"",""telegram_chat_id"":""42""}");
   Put (Root & "/server.json",
        "{""host"":""local.example"",""smtp_url"":""smtp://mail.example"","
        & """smtp_password"":""secret"",""disable_notify_webhook"":true}");
   Put (Root & "/user/carol/notify/.seen-abc", "x");
   Stabbypossum_Storage.Remove_Notification_Channels (Config);
   Check (not Ada.Directories.Exists (Root & "/user/carol/notify"),
          "the old notification records go");
   declare
      User_JSON : constant Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Read
          (Stabbypossum_FS.Read_Text_File_Under
             (Root, Root & "/user/carol/user.json"));
      Server_JSON : constant Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Read
          (Stabbypossum_FS.Read_Text_File_Under (Root, Root & "/server.json"));
   begin
      Check (Stabbypossum_JSON.String_Field (User_JSON, "uid") = "carol"
             and then Stabbypossum_JSON.Field_Count (User_JSON) = 1,
             "only the notification settings leave user.json");
      Check (Stabbypossum_JSON.String_Field (Server_JSON, "host")
               = "local.example"
             and then Stabbypossum_JSON.Field_Count (Server_JSON) = 1,
             "only the mail settings leave server.json");
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("purge skeleton selftest OK");
   else
      Ada.Text_IO.Put_Line ("purge skeleton selftest FAILED:" & Failures'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Purge_Skeleton_Selftest;
