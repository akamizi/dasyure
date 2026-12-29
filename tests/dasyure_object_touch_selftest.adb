--  Object_Touch marks a cached object fresh and changes nothing else.
--
--  An actor that cannot be refreshed (gone, unreachable) is touched so
--  that it is not asked again for 36 hours.  The refresh is queued once
--  per local user who meets the actor, so several workers touch the same
--  file at the same moment.  Touch used to read the file and write it
--  back whole, under the file's write lock: in production nine workers
--  for one deleted actor waited on each other, and four gave up with
--  fs.mutex acquire-timeout at ERR.  A touch now sets the modification
--  time only: the bytes stay as they were, and every worker succeeds.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;
with GNAT.OS_Lib;

with Dasyure_JSON;
with Dasyure_Server_Config;
with Dasyure_Storage;

procedure Dasyure_Object_Touch_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Bytes (Path : String) return String is
      use Ada.Streams.Stream_IO;
      File   : File_Type;
      Result : Unbounded_String;
   begin
      Open (File, In_File, Path);
      while not End_Of_File (File) loop
         declare
            C : Character;
         begin
            Character'Read (Stream (File), C);
            Append (Result, C);
         end;
      end loop;
      Close (File);
      return To_String (Result);
   end Bytes;

   procedure Put_Bytes (Path, Data : String) is
      use Ada.Streams.Stream_IO;
      File : File_Type;
   begin
      Create (File, Out_File, Path);
      String'Write (Stream (File), Data);
      Close (File);
   end Put_Bytes;

   Root   : constant String := Ada.Command_Line.Argument (1);
   Config : Dasyure_Server_Config.Server_Config;
   ID     : constant String := "https://remote.example/users/gone";
   Day    : constant Duration := 24.0 * 3600.0;
begin
   Config.Basedir := To_Unbounded_String (Root);
   Config.Baseurl := To_Unbounded_String ("https://local.example");

   Check (Dasyure_Storage.Overwrite_Object
            (Config, ID,
             Dasyure_JSON.Read
               ("{""id"":""" & ID & """,""type"":""Person""}")),
          "the actor is stored");

   declare
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Root, "object"),
           GNAT.MD5.Digest (ID) & ".json");
      --  Spaced as a remote server may send it: a rewrite would not keep it.
      Original : constant String :=
        "{ ""id"": """ & ID & """,  ""type"": ""Person"" }";
      Old : constant GNAT.OS_Lib.OS_Time :=
        GNAT.OS_Lib.GM_Time_Of (2020, 1, 1, 0, 0, 0);
      Success : Boolean;
   begin
      Put_Bytes (Path, Original);
      GNAT.OS_Lib.Set_File_Last_Modify_Time_Stamp (Path, Old);
      Check (Dasyure_Storage.Object_Age_Seconds (Config, ID) > 2.0 * Day,
             "the actor is stale before the touch");

      Success := Dasyure_Storage.Object_Touch (Config, ID);
      Check (Success, "the touch succeeds");
      Check (Dasyure_Storage.Object_Age_Seconds (Config, ID) < 60.0,
             "the actor is fresh after the touch");
      Check (Bytes (Path) = Original,
             "the touch leaves the file's bytes as they were");

      --  Many workers at once, as one actor met by many local users.
      GNAT.OS_Lib.Set_File_Last_Modify_Time_Stamp (Path, Old);
      declare
         Workers : constant := 16;
         type Result_Array is array (1 .. Workers) of Boolean;
         Results : Result_Array := [others => False];

         task type Toucher is
            entry Start (Slot : Positive);
         end Toucher;

         task body Toucher is
            Mine : Positive;
         begin
            accept Start (Slot : Positive) do
               Mine := Slot;
            end Start;
            Results (Mine) := Dasyure_Storage.Object_Touch (Config, ID);
         end Toucher;
      begin
         declare
            Pool : array (1 .. Workers) of Toucher;
         begin
            for Slot in Pool'Range loop
               Pool (Slot).Start (Slot);
            end loop;
         end;
         for Slot in Results'Range loop
            Check (Results (Slot),
                   "concurrent touch" & Slot'Image & " succeeds");
         end loop;
      end;
      Check (Dasyure_Storage.Object_Age_Seconds (Config, ID) < 60.0,
             "the actor is fresh after the concurrent touches");
      Check (Bytes (Path) = Original,
             "the concurrent touches leave the bytes as they were");
   end;

   Check (not Dasyure_Storage.Object_Touch
            (Config, "https://remote.example/users/never-stored"),
          "a touch of an object never stored fails");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("object touch selftest ok");
   else
      Ada.Text_IO.Put_Line
        ("object touch selftest:" & Failures'Image & " failures");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Object_Touch_Selftest;
