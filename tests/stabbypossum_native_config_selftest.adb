with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Stabbypossum_FS;
with Stabbypossum_JSON;
with Stabbypossum_Server_Config;
with Stabbypossum_Email_Delivery;

procedure Stabbypossum_Native_Config_Selftest is
   Root : constant String := Ada.Command_Line.Argument (1);
   Path : constant String := Ada.Directories.Compose (Root, "server.json");
   About : constant String := "Ada/SPARK ""test"" " & ASCII.LF & "Büro";
begin
   -- The caller supplies an isolated, already-created tmpfs fixture directory.
   -- "disable_inbox_collection" is read by nothing since 1.4.31: a file
   -- written before still loads.
   pragma Assert (Stabbypossum_FS.Write_Exact_Text_File_Under
     (Root, Path,
      "{""host"":""test.example"",""port"":8001,""title"":""Büro"","
      & """disable_inbox_collection"":true,"
      & """admin_email"":""admin@example.test"",""about"":""original"","
      & """http_headers"":{""X-Test"":""present""}}"));
   declare
      Config : constant Stabbypossum_Server_Config.Server_Config :=
        Stabbypossum_Server_Config.Load (Root);
      Profile : Stabbypossum_Server_Config.Public_Profile :=
        Stabbypossum_Server_Config.Load_Public_Profile (Config);
   begin
      pragma Assert (To_String (Config.Host) = "test.example" and Config.Port = 8001);
      pragma Assert (To_String (Config.Title) = "Büro");
      pragma Assert (Stabbypossum_JSON.String_Field (Config.HTTP_Headers, "X-Test") = "present");
      pragma Assert (not Stabbypossum_Email_Delivery.Enabled (Config));
      pragma Assert (To_String (Profile.About) = "original");
      pragma Assert (Stabbypossum_Server_Config.Save_Public_Profile
        (Config, About, "new@example.test"));
      Profile := Stabbypossum_Server_Config.Load_Public_Profile (Config);
      pragma Assert (To_String (Profile.About) = About);
      pragma Assert (To_String (Profile.Admin_Email) = "new@example.test");
      pragma Assert (Stabbypossum_JSON.Is_Valid_JSON
        (Stabbypossum_FS.Read_Text_File_Under (Root, Path)));
   end;
   pragma Assert (Stabbypossum_FS.Write_Exact_Text_File_Under
     (Root, Path, "{""host"":""one"",""host"":""two""}"));
   declare
      Rejected : Boolean := False;
   begin
      begin
         declare
            Config : constant Stabbypossum_Server_Config.Server_Config :=
              Stabbypossum_Server_Config.Load (Root);
            pragma Unreferenced (Config);
         begin
            null;
         end;
      exception
         when Constraint_Error => Rejected := True;
      end;
      pragma Assert (Rejected);
   end;
   Ada.Text_IO.Put_Line ("native configuration facade selftest: OK");
end Stabbypossum_Native_Config_Selftest;
