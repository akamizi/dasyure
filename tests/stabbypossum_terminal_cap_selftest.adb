--  Terminal keeps at most Spool_Terminal_Max_Items per partition: with
--  1030 jobs younger than the retention, the purge leaves the 1024 most
--  recent and removes the six oldest.
--
--  Runs against an empty directory given as the only argument.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.OS_Lib;

with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_Retention;

procedure Stabbypossum_Terminal_Cap_Selftest is
   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Failures : Natural := 0;

   procedure Check (OK : Boolean; Name : String) is
   begin
      if OK then
         Ada.Text_IO.Put_Line ("ok   " & Name);
      else
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failures := Failures + 1;
      end if;
   end Check;

   Shard : constant String :=
     Base & "/spool/p-g/terminal/202611/a";
   Total : constant := 1030;

   function Name_Of (I : Positive) return String is
      Image : constant String := Natural'Image (1_000_000 + I);
   begin
      return "1795100000" & Image (Image'Last - 5 .. Image'Last)
        & "-000.json";
   end Name_Of;

   Config : Stabbypossum_Server_Config.Server_Config;
   Now : constant GNAT.OS_Lib.OS_Time := GNAT.OS_Lib.Current_Time;
   Now_Seconds : Long_Integer;
   Left : Natural := 0;
   Done : Boolean;
begin
   if Base = "" then
      Ada.Text_IO.Put_Line ("usage: terminal_cap_selftest <empty-dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Now_Seconds := Long_Integer (GNAT.OS_Lib.To_C (Now));
   Ada.Directories.Create_Path (Shard);
   for I in 1 .. Total loop
      declare
         Path : constant String := Shard & "/" & Name_Of (I);
         File : Ada.Text_IO.File_Type;
      begin
         Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Path);
         Ada.Text_IO.Put (File, "{}");
         Ada.Text_IO.Close (File);
         --  The first written is the oldest: one minute apart, all within
         --  the last day, so the age rule removes none.
         GNAT.OS_Lib.Set_File_Last_Modify_Time_Stamp
           (Path, GNAT.OS_Lib.To_Ada
              (GNAT.OS_Lib.time_t (Now_Seconds - Long_Integer (Total - I) * 60)));
      end;
   end loop;

   Config.Basedir := To_Unbounded_String (Base);
   Config.Spool_Terminal_Retention_Days := 7;
   Config.Spool_Terminal_Max_Items := 1024;
   Done := Stabbypossum_Spool_Retention.Purge_Folder
     (Config, Stabbypossum_Spool_Helpers.V2_Terminal, 7);
   Check (Done, "purge finished without failures");

   for I in 1 .. Total loop
      if Ada.Directories.Exists (Shard & "/" & Name_Of (I)) then
         Left := Left + 1;
      end if;
   end loop;
   Check (Left = 1024, "1024 left of" & Total'Image & ", found" & Left'Image);
   Check ((for all I in 1 .. 6 =>
             not Ada.Directories.Exists (Shard & "/" & Name_Of (I)))
          and then Ada.Directories.Exists (Shard & "/" & Name_Of (7))
          and then Ada.Directories.Exists (Shard & "/" & Name_Of (Total)),
          "the six oldest removed, the newest kept");

   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("terminal cap selftest: all passed");
   end if;
end Stabbypossum_Terminal_Cap_Selftest;
