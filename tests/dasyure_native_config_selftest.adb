with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Dasyure_FS;
with Dasyure_JSON;
with Dasyure_Server_Config;

procedure Dasyure_Native_Config_Selftest is
   Root : constant String := Ada.Command_Line.Argument (1);
   Path : constant String := Ada.Directories.Compose (Root, "server.json");
   About : constant String := "Ada/SPARK ""test"" " & ASCII.LF & "Büro";
begin
   -- The caller supplies an isolated, already-created tmpfs fixture directory.
   -- "disable_inbox_collection" is read by nothing since 1.4.31: a file
   -- written before still loads.
   pragma Assert (Dasyure_FS.Write_Exact_Text_File_Under
     (Root, Path,
      "{""host"":""test.example"",""port"":8001,""title"":""Büro"","
      & """disable_inbox_collection"":true,"
      & """admin_email"":""admin@example.test"",""about"":""original"","
      & """http_headers"":{""X-Test"":""present""}}"));
   declare
      Config : constant Dasyure_Server_Config.Server_Config :=
        Dasyure_Server_Config.Load (Root);
      Profile : Dasyure_Server_Config.Public_Profile :=
        Dasyure_Server_Config.Load_Public_Profile (Config);
   begin
      pragma Assert (To_String (Config.Host) = "test.example" and Config.Port = 8001);
      pragma Assert (To_String (Config.Title) = "Büro");
      pragma Assert (Dasyure_JSON.String_Field (Config.HTTP_Headers, "X-Test") = "present");
      pragma Assert (To_String (Profile.About) = "original");
      pragma Assert (Dasyure_Server_Config.Save_Public_Profile
        (Config, About, "new@example.test"));
      Profile := Dasyure_Server_Config.Load_Public_Profile (Config);
      pragma Assert (To_String (Profile.About) = About);
      pragma Assert (To_String (Profile.Admin_Email) = "new@example.test");
      pragma Assert (Dasyure_JSON.Is_Valid_JSON
        (Dasyure_FS.Read_Text_File_Under (Root, Path)));
   end;
   pragma Assert (Dasyure_FS.Write_Exact_Text_File_Under
     (Root, Path, "{""host"":""one"",""host"":""two""}"));
   declare
      Rejected : Boolean := False;
   begin
      begin
         declare
            Config : constant Dasyure_Server_Config.Server_Config :=
              Dasyure_Server_Config.Load (Root);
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
end Dasyure_Native_Config_Selftest;
