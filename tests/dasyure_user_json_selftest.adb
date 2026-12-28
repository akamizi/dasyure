--  user.json is one file that many requests change, each its own fields:
--  the settings pages, a client's profile update, a followed hashtag, an
--  alias, a feed.  Two changes made at once are both kept, and a file
--  that cannot be read is never replaced by what little a request knows
--  of the account: that lost the public key, and the account with it.
--
--  Runs against an empty directory given as the only argument.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Dasyure_FS;
with Dasyure_HTTP_Fields;
with Dasyure_HTTP_Request;
with Dasyure_HTTP_Response;
with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Log;
with Dasyure_MastoAPI;
with Dasyure_OAuth;
with Dasyure_Server_Config;
with Dasyure_Storage;
with Dasyure_UI;
with Dasyure_UI_Panels;

procedure Dasyure_User_JSON_Selftest is
   Base : constant String :=
     Ada.Directories.Compose (Ada.Command_Line.Argument (1), "data");
   UID   : constant String := "alice";
   Token : constant String := "0123456789abcdef0123456789abcdef";
   Path  : constant String := Base & "/user/" & UID & "/user.json";
   Key   : constant String := "the-public-key";

   Rounds : constant := 200;

   Config   : Dasyure_Server_Config.Server_Config;
   User     : Dasyure_Storage.User;
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   procedure Put_File (Text : String) is
   begin
      if not Dasyure_FS.Write_Text_File_Under (Base, Path, Text) then
         raise Program_Error with "cannot write " & Path;
      end if;
   end Put_File;

   procedure Fresh_Account is
   begin
      Put_File
        ("{""uid"":""alice"",""name"":""Alice"",""passwd"":""x"","
         & """published"":""2026-01-01T00:00:00Z"","
         & """public_key"":""" & Key & """}");
   end Fresh_Account;

   function Request (Method, Target : String) return Dasyure_HTTP_Request.Data
   is
      Headers : Dasyure_HTTP_Fields.List;
   begin
      Dasyure_HTTP_Fields.Add (Headers, "Host", "here.example");
      Dasyure_HTTP_Fields.Add (Headers, "Authorization", "Bearer " & Token);
      return Dasyure_HTTP_Request.Build
        (Method, Target, Headers, Null_Unbounded_String);
   end Request;

   --  The changes: each writes one field of its own, by the way a user's
   --  or a worker's request takes, and says whether it was accepted.
   type Change is access function return Boolean;

   function OK (Answer : Dasyure_HTTP_Response.Data) return Boolean is
     (Dasyure_HTTP_Response.Status_Code (Answer) in 200 .. 399);

   function Web_Publishing return Boolean is
     (OK (Dasyure_UI.Save_Settings
            (Request ("POST", "/alice/admin/publishing?auto_boost=on"),
             User, Config, Which => Dasyure_UI_Panels.Publishing)));

   function Web_Languages return Boolean is
     (OK (Dasyure_UI.Save_Settings
            (Request ("POST", "/alice/admin/languages?post_langs=it"),
             User, Config, Which => Dasyure_UI_Panels.Languages)));

   function API_Profile return Boolean is
     (OK (Dasyure_MastoAPI.Handle_Patch
            (Request
               ("PATCH", "/api/v1/accounts/update_credentials"
                & "?source%5Bprivacy%5D=private"), Config)));

   function Follow_Ada return Boolean is
     (OK (Dasyure_MastoAPI.Handle_Post
            (Request ("POST", "/api/v1/tags/ada/follow"), Config)));

   function Follow_Spark return Boolean is
     (OK (Dasyure_MastoAPI.Handle_Post
            (Request ("POST", "/api/v1/tags/spark/follow"), Config)));

   function Alias return Boolean is
     (Dasyure_Storage.Set_User_Alias
        (User, "https://there.example/alice", "alice@there.example"));

   function Feed_Fields return Boolean is
      Fields : Value := Create_Object;
   begin
      Set_Field (Fields, "feed_checked", "now");
      return Dasyure_Storage.Set_User_Fields (User, Fields);
   end Feed_Fields;

   --  Runs One and, After later, Two, each in a task of its own.
   procedure Together
     (One, Two         : Change;
      After            : Duration;
      One_Done, Two_Done : out Boolean)
   is
      Done : array (1 .. 2) of Boolean := [others => False];
   begin
      declare
         task type Runner (Which : Positive) is
            entry Start;
         end Runner;
         task body Runner is
         begin
            accept Start;
            if Which = 2 and then After > 0.0 then
               delay After;
            end if;
            Done (Which) := (if Which = 1 then One.all else Two.all);
         exception
            --  The server answers 500: refused, as Done says already.
            when others =>
               null;
         end Runner;
         First  : Runner (1);
         Second : Runner (2);
      begin
         First.Start;
         Second.Start;
      end;
      One_Done := Done (1);
      Two_Done := Done (2);
   end Together;

   --  One and Two at once, Rounds times: each says it was accepted, and
   --  then the file holds what each wrote, and still the key.
   procedure Both_Kept
     (Label : String; One, Two : Change; One_Wrote, Two_Wrote : String)
   is
      Refused, Lost, Keyless : Natural := 0;
      One_Done, Two_Done : Boolean;
   begin
      --  One after the other first: what is looked for below is there.
      Fresh_Account;
      One_Done := One.all;
      Two_Done := Two.all;
      declare
         Text : constant String := Write (Read
           (Dasyure_FS.Read_Text_File (Path)));
      begin
         Check (One_Done and then Two_Done
                and then Ada.Strings.Fixed.Index (Text, One_Wrote) /= 0
                and then Ada.Strings.Fixed.Index (Text, Two_Wrote) /= 0,
                Label & ": one after the other, left " & Text);
      end;

      for Round in 1 .. Rounds loop
         Fresh_Account;
         Together (One, Two, 0.0, One_Done, Two_Done);
         declare
            Text : constant String := Write (Read
              (Dasyure_FS.Read_Text_File (Path)));
            function Has (Pattern : String) return Boolean is
              (Ada.Strings.Fixed.Index (Text, Pattern) /= 0);
         begin
            if not (One_Done and then Two_Done) then
               Refused := Refused + 1;
            elsif not (Has (One_Wrote) and then Has (Two_Wrote)) then
               Lost := Lost + 1;
            end if;
            if not Has (Key) then
               Keyless := Keyless + 1;
            end if;
         end;
      end loop;
      Check (Refused = 0, Label & ": refused" & Refused'Image
             & " of" & Integer'Image (Rounds));
      Check (Lost = 0, Label & ": a change was lost" & Lost'Image
             & " times of" & Integer'Image (Rounds));
      Check (Keyless = 0, Label & ": the key was lost" & Keyless'Image
             & " times of" & Integer'Image (Rounds));
   end Both_Kept;

   Broken : Unbounded_String;

   function Break_File return Boolean is
   begin
      Put_File (To_String (Broken));
      return True;
   end Break_File;

   --  The file becomes unreadable at some moment of the request, a later
   --  one every round.  What it holds afterwards is what broke it, or
   --  the whole account: never an account without its key.
   procedure Never_Reduced (Label : String; Item : Change; Text : String) is
      Reduced : Natural := 0;
      Item_Done, Broke : Boolean;
   begin
      Broken := To_Unbounded_String (Text);
      for Round in 0 .. 2 * Rounds loop
         Fresh_Account;
         Together (Item, Break_File'Unrestricted_Access,
                   Round * 0.000_02, Item_Done, Broke);
         declare
            Now : constant String := Dasyure_FS.Read_Text_File (Path);
         begin
            if Ada.Strings.Fixed.Index (Now, Key) = 0
              and then Ada.Strings.Fixed.Trim
                (Now, Ada.Strings.Both) /= Text
            then
               Reduced := Reduced + 1;
               if Reduced = 1 then
                  Ada.Text_IO.Put_Line ("left: " & Now);
               end if;
            end if;
         end;
      end loop;
      Check (Reduced = 0, Label & ": the account was replaced by a reduced one"
             & Reduced'Image & " times");
   end Never_Reduced;
begin
   Dasyure_Log.Initialize (False);
   if not Dasyure_Storage.Initialize_Server
     (Base, "127.0.0.1", 8123, "here.example", "", "")
   then
      raise Program_Error with "cannot initialise " & Base;
   end if;
   Config := Dasyure_Server_Config.Load (Base);
   Fresh_Account;
   if not Dasyure_FS.Write_Text_File_Under
     (Base, Dasyure_OAuth.Token_Path (Config, Token),
      "{""token"":""" & Token & """,""client_id"":"""",""uid"":""alice""}")
     or else not Dasyure_Storage.Open_User (Config, UID, User)
   then
      raise Program_Error with "cannot open the account";
   end if;

   Both_Kept
     ("alias and feed fields",
      Alias'Unrestricted_Access, Feed_Fields'Unrestricted_Access,
      "alice@there.example", """feed_checked"":""now""");
   Both_Kept
     ("two settings pages",
      Web_Publishing'Unrestricted_Access, Web_Languages'Unrestricted_Access,
      """auto_boost"":true", """post_langs"":""it""");
   Both_Kept
     ("a client's profile and a settings page",
      API_Profile'Unrestricted_Access, Web_Languages'Unrestricted_Access,
      """private"":true", """post_langs"":""it""");
   Both_Kept
     ("two followed hashtags",
      Follow_Ada'Unrestricted_Access, Follow_Spark'Unrestricted_Access,
      """#ada""", """#spark""");

   Never_Reduced
     ("a client's profile, file cut short",
      API_Profile'Unrestricted_Access, "{");
   Never_Reduced
     ("a client's profile, file not an object",
      API_Profile'Unrestricted_Access, "[]");
   Never_Reduced
     ("a settings page, file not an object",
      Web_Languages'Unrestricted_Access, "[]");
   Never_Reduced
     ("a followed hashtag, file not an object",
      Follow_Ada'Unrestricted_Access, "[]");

   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("user.json selftest: PASS");
   end if;
end Dasyure_User_JSON_Selftest;
