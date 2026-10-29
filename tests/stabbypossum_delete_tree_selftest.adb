--  Removing a large tree holds the storage lock one file at a time: a
--  writer waiting for it waits for one unlink, not for thirty thousand.
--  Production saw three writes time out while an earlier timeline store
--  was removed under one hold.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Text_IO;

with Stabbypossum_FS;

procedure Stabbypossum_Delete_Tree_Selftest is
   use type Ada.Calendar.Time;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Base : constant String := Ada.Command_Line.Argument (1);
   Tree : constant String := Ada.Directories.Compose (Base, "tree");

   function Img (N : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));

   protected Done is
      procedure Set;
      function Is_Set return Boolean;
   private
      Flag : Boolean := False;
   end Done;

   protected body Done is
      procedure Set is
      begin
         Flag := True;
      end Set;
      function Is_Set return Boolean is (Flag);
   end Done;

   Longest_Wait : Duration := 0.0;
   Waits        : Natural := 0;

   --  Takes the lock again and again while the tree goes, and keeps the
   --  longest wait.
   task Writer is
      entry Start;
      entry Finish;
   end Writer;

   task body Writer is
   begin
      accept Start;
      while not Done.Is_Set loop
         declare
            T0 : constant Ada.Calendar.Time := Ada.Calendar.Clock;
         begin
            if Stabbypossum_FS.Try_Acquire ("selftest-writer", Timeout => 10.0) then
               Longest_Wait := Duration'Max (Longest_Wait, Ada.Calendar.Clock - T0);
               Waits := Waits + 1;
               Stabbypossum_FS.Release;
            end if;
         end;
         delay 0.001;
      end loop;
      accept Finish;
   end Writer;
begin
   for D in 1 .. 30 loop
      declare
         Folder : constant String := Ada.Directories.Compose (Tree, "d" & Img (D));
      begin
         Ada.Directories.Create_Path (Ada.Directories.Compose (Folder, "inner"));
         for F in 1 .. 1_000 loop
            declare
               File : Ada.Text_IO.File_Type;
            begin
               Ada.Text_IO.Create
                 (File, Ada.Text_IO.Out_File,
                  Ada.Directories.Compose
                    ((if F mod 2 = 0 then Folder
                      else Ada.Directories.Compose (Folder, "inner")),
                     "f" & Img (F) & ".json"));
               Ada.Text_IO.Close (File);
            end;
         end loop;
      end;
   end loop;

   Writer.Start;
   declare
      T0 : constant Ada.Calendar.Time := Ada.Calendar.Clock;
   begin
      Stabbypossum_FS.Delete_Tree (Tree);
      Done.Set;
      Writer.Finish;
      Ada.Text_IO.Put_Line
        ("removed in" & Duration'Image (Ada.Calendar.Clock - T0)
         & "s, writer took the lock" & Natural'Image (Waits)
         & " times, longest wait" & Duration'Image (Longest_Wait) & "s");
   end;

   Check (not Ada.Directories.Exists (Tree), "the tree is gone");
   Check (Waits > 1, "the writer got the lock while the tree went");
   Check (Longest_Wait < 0.05,
          "no wait longer than a few unlinks:" & Duration'Image (Longest_Wait));

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("delete tree selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Delete_Tree_Selftest;
