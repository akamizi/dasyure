--  An upload is written from where it was built, on the heap: a file of
--  megabytes passed as an Unbounded_String leaves the writing task's
--  secondary stack small, and the file on disk is the same bytes.  Turned
--  into one String first, as uploads were, it stayed on the HTTP task's
--  secondary stack for good.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Direct_IO;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.Secondary_Stack_Info;

with Dasyure_FS;

procedure Dasyure_Secret_Write_Selftest is
   Size  : constant := 4 * 2 ** 20;
   Root  : constant String :=
     Ada.Directories.Compose
       (Ada.Directories.Current_Directory, "secret-write-selftest");
   Path  : constant String := Ada.Directories.Compose (Root, "upload-test");
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   --  The byte at Index, so the file can be checked whole.
   function Expected (Index : Positive) return Character is
     (Character'Val ((Index * 7 + Index / 4096) mod 256));

   protected Results is
      procedure Put (Written : Boolean; Peak : Long_Long_Integer);
      function Written return Boolean;
      function Peak return Long_Long_Integer;
   private
      W : Boolean := False;
      P : Long_Long_Integer := -1;
   end Results;

   protected body Results is
      procedure Put (Written : Boolean; Peak : Long_Long_Integer) is
      begin
         W := Written;
         P := Peak;
      end Put;
      function Written return Boolean is (W);
      function Peak return Long_Long_Integer is (P);
   end Results;

   procedure Run is
      task Writer;
      task body Writer is
         Data : Ada.Strings.Unbounded.Unbounded_String;
         Chunk : String (1 .. 1024);
      begin
         for Block in 0 .. Size / Chunk'Length - 1 loop
            for Offset in Chunk'Range loop
               Chunk (Offset) := Expected (Block * Chunk'Length + Offset);
            end loop;
            Ada.Strings.Unbounded.Append (Data, Chunk);
         end loop;
         declare
            Done : constant Boolean :=
              Dasyure_FS.Write_Secret_File_Under
                (Root, Path, Data, Overwrite => True);
         begin
            Results.Put (Done, GNAT.Secondary_Stack_Info.SS_Get_Max);
         end;
      end Writer;
   begin
      null;   --  Run returns once Writer is done.
   end Run;

   function Same_Bytes return Boolean is
      package Byte_IO is new Ada.Direct_IO (Character);
      File : Byte_IO.File_Type;
      Item : Character;
      Same : Boolean := True;
      use type Ada.Directories.File_Size;
   begin
      if Ada.Directories.Size (Path) /= Size then
         return False;
      end if;
      Byte_IO.Open (File, Byte_IO.In_File, Path);
      for Index in 1 .. Size loop
         Byte_IO.Read (File, Item);
         if Item /= Expected (Index) then
            Same := False;
            exit;
         end if;
      end loop;
      Byte_IO.Close (File);
      return Same;
   end Same_Bytes;

begin
   Ada.Directories.Create_Path (Root);
   Run;
   Check (Results.Written, "a 4 MiB upload is written");
   Check (Results.Written and then Same_Bytes,
          "the file holds the same bytes");
   Check (Results.Peak in 0 .. 64 * 1024,
          "a 4 MiB upload leaves the secondary stack small:"
          & Results.Peak'Image);
   if Ada.Directories.Exists (Path) then
      Ada.Directories.Delete_File (Path);
   end if;
   if Failures = 0 then
      Ada.Text_IO.Put_Line ("secret write selftest ok: secondary stack"
                            & Results.Peak'Image & " B for 4 MiB");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Secret_Write_Selftest;
