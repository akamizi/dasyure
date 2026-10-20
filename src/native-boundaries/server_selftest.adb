with Native_HTTP_Server; use Native_HTTP_Server;
with Ada.Text_IO;
with Ada.Command_Line;
with Ada.Directories;
with Stabbypossum_HTTP_Service;
with Server_Fixture_Handler;
with Stabbypossum_FS;
procedure Server_Selftest is
   Item : Server;
   OK : Boolean;
begin
   Poll (Item, OK);
   pragma Assert (not OK);
   for I in 1 .. 100 loop
      Start (Item, OK);
      pragma Assert (OK and Port (Item) > 0);
      Start (Item, OK);
      pragma Assert (not OK);
      Poll (Item, OK);
      pragma Assert (OK);
      Stop (Item);
      Stop (Item);
      pragma Assert (Port (Item) = 0);
   end loop;
   Start (Item, OK);
   pragma Assert (OK); -- scope finalization owns the last daemon
   declare
      Other : Server;
   begin
      Start (Other, null, OK, Address => "127.0.0.1", Listen_Port => Port (Item));
      pragma Assert (not OK); -- reuse-address must not hide a competing listener
      Start (Other, null, OK, Address => "not-an-address");
      pragma Assert (not OK);
      Start (Other, null, OK, Listen_Port => 65_536);
      pragma Assert (not OK);
   end;
   Ada.Text_IO.Put_Line ("MHD lifecycle PASS (no HTTP requests)");
   if Ada.Command_Line.Argument_Count = 1 then
      declare
         Root : constant String := Ada.Command_Line.Argument (1);
         Path : constant String := Root & "/http.sock";
         Owner : Stabbypossum_HTTP_Service.Service;
         Other : Server;
      begin
         Stabbypossum_HTTP_Service.Start
           (Owner, Server_Fixture_Handler.Process'Access, Address => Path,
            Port => 0, Upload_Root => Root, Max_Body_Bytes => 1024, Success => OK);
         pragma Assert (OK and then Ada.Directories.Exists (Path));
         Start (Other, null, OK, Address => Path);
         pragma Assert (not OK and then Ada.Directories.Exists (Path));
         Stabbypossum_HTTP_Service.Stop (Owner);
         pragma Assert (not Ada.Directories.Exists (Path));
         pragma Assert (Stabbypossum_FS.Write_Raw_File_Under (Root, Path, "preserve"));
         Start (Other, null, OK, Address => Path);
         pragma Assert (not OK);
         pragma Assert (Stabbypossum_FS.Read_Raw_File_Under (Root, Path) = "preserve");
         Ada.Text_IO.Put_Line ("Unix listener lifecycle, collision and ownership PASS");
      end;
   end if;
end Server_Selftest;
