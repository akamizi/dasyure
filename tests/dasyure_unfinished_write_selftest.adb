--  A write that cannot finish, as on a full disk, says so, leaves the file
--  that was there as it was, takes its unfinished temporary file away, and
--  lets the next write of the same file through.  The full disk is a limit
--  on the size of a file: past it every write fails, as with no room left.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with Interfaces.C;
with System;
with System.Storage_Elements;

with Dasyure_FS;

procedure Dasyure_Unfinished_Write_Selftest is
   use type Interfaces.C.int;
   use type Interfaces.C.unsigned_long;

   Root  : constant String :=
     Ada.Directories.Compose
       (Ada.Directories.Current_Directory, "unfinished-write-selftest");
   Spool : constant String := Ada.Directories.Compose (Root, "spool");
   Room  : constant := 64 * 1024;
   Lines : constant := 16 * 1024;
   Failures : Natural := 0;

   type Limit is record
      Soft, Hard : Interfaces.C.unsigned_long;
   end record with Convention => C;

   function Get_Limit
     (Resource : Interfaces.C.int; Value : out Limit) return Interfaces.C.int
     with Import, Convention => C, External_Name => "getrlimit";
   function Set_Limit
     (Resource : Interfaces.C.int; Value : Limit) return Interfaces.C.int
     with Import, Convention => C, External_Name => "setrlimit";
   function Signal
     (Number : Interfaces.C.int; Handler : System.Address)
      return System.Address
     with Import, Convention => C, External_Name => "signal";

   File_Size : constant := 1;    --  RLIMIT_FSIZE
   Too_Big   : constant := 25;   --  SIGXFSZ
   Usual     : Limit;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   procedure Set_Room (Full : Boolean) is
      Now : constant Limit :=
        (Soft => (if Full then Room else Usual.Soft), Hard => Usual.Hard);
   begin
      if Set_Limit (File_Size, Now) /= 0 then
         raise Program_Error with "setrlimit";
      end if;
   end Set_Room;

   --  Lines of 64 bytes, 1 MiB in all.
   function Long_Text return String is
      Text : String (1 .. Lines * 64) := [others => 'x'];
   begin
      for Line in 1 .. Lines loop
         Text (Line * 64) := ASCII.LF;
      end loop;
      return Text;
   end Long_Text;

   Big : constant String := Long_Text;

   function Files (Folder : String) return Natural is
      Count : Natural := 0;
      procedure One (Item : Ada.Directories.Directory_Entry_Type) is
         pragma Unreferenced (Item);
      begin
         Count := Count + 1;
      end One;
   begin
      Ada.Directories.Search
        (Folder, "", [Ada.Directories.Ordinary_File => True, others => False],
         One'Access);
      return Count;
   end Files;

   generic
      Label  : String;
      Folder : String;
      Before : String;   --  what the file holds first
      with function Write (Path : String) return Boolean;
   procedure Try;

   procedure Try is
      use type Ada.Directories.File_Size;
      Path : constant String := Ada.Directories.Compose (Folder, "target");
      Done : Boolean := True;
   begin
      if Ada.Directories.Exists (Folder) then
         Ada.Directories.Delete_Tree (Folder);
      end if;
      Ada.Directories.Create_Path (Folder);
      Check (Dasyure_FS.Write_Raw_File_Under (Root, Path, Before),
             Label & ": the first file is written");
      Set_Room (Full => True);
      begin
         Done := Write (Path);
      exception
         when Error : others =>
            Set_Room (Full => False);
            Check (False, Label & ": raised "
                   & Ada.Exceptions.Exception_Name (Error));
      end;
      Set_Room (Full => False);
      Check (not Done, Label & ": a write without room says so");
      Check (Files (Folder) = 1,
             Label & ": no unfinished file is left:" & Files (Folder)'Image);
      Check (Ada.Directories.Size (Path) = Before'Length,
             Label & ": the file that was there is as it was");
      Check (Write (Path), Label & ": the next write goes through");
      Check (Files (Folder) = 1, Label & ": and leaves one file");
      Ada.Directories.Delete_Tree (Folder);
   end Try;

   Plain : constant String := Ada.Directories.Compose (Root, "plain");

   function Text (Path : String) return Boolean is
     (Dasyure_FS.Write_Text_File_Under (Root, Path, Big));
   function Secret (Path : String) return Boolean is
     (Dasyure_FS.Write_Secret_File_Under (Root, Path, Big));
   function Upload (Path : String) return Boolean is
     (Dasyure_FS.Write_Secret_File_Under
        (Root, Path, Ada.Strings.Unbounded.To_Unbounded_String (Big)));
   function Raw (Path : String) return Boolean is
     (Dasyure_FS.Write_Raw_File_Under (Root, Path, Big));
   function Control (Path : String) return Boolean is
     (Dasyure_FS.Write_Durable_Exact_Text_File_Under
        (Root, Path, Big, Overwrite => True));
   function Durable (Path : String) return Boolean is
     (Dasyure_FS.Write_Durable_Exact_Storage_File_Under (Root, Path, Big));
   function Append (Path : String) return Boolean is
     (Dasyure_FS.Append_Line_Under (Root, Path, "one more"));
   function Delete (Path : String) return Boolean is
     (Dasyure_FS.Delete_Line_Under (Root, Path, "not there"));

   procedure Try_Text is new Try ("text", Plain, "old", Text);
   procedure Try_Secret is new Try ("secret", Plain, "old", Secret);
   procedure Try_Upload is new Try ("upload", Plain, "old", Upload);
   procedure Try_Raw is new Try ("raw", Plain, "old", Raw);
   procedure Try_Control is new Try ("control", Spool, "old", Control);
   procedure Try_Durable is new Try ("durable", Plain, "old", Durable);
   procedure Try_Append is new Try ("append", Plain, Big, Append);
   procedure Try_Delete is new Try ("delete", Plain, Big, Delete);

   Ignored : System.Address;
begin
   if Get_Limit (File_Size, Usual) /= 0 then
      raise Program_Error with "getrlimit";
   end if;
   --  SIG_IGN: the write fails instead of ending the program.
   Ignored := Signal (Too_Big, System.Storage_Elements.To_Address (1));
   Ada.Directories.Create_Path (Root);

   Try_Text;
   Try_Secret;
   Try_Upload;
   Try_Raw;
   Try_Control;
   Try_Durable;
   Try_Append;
   Try_Delete;

   Ada.Directories.Delete_Tree (Root);
   if Failures = 0 then
      Ada.Text_IO.Put_Line ("unfinished write selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Unfinished_Write_Selftest;
