--  Which replies of a discussion a user has read, as user/<uid>/forum.json
--  keeps it.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.OS_Lib;

with Dasyure_Forum_Helpers;
with Dasyure_Forum_Marks; use Dasyure_Forum_Marks;
with Dasyure_FS;
with Dasyure_Server_Config;

procedure Dasyure_Forum_Marks_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Base : constant String := Ada.Command_Line.Argument (1);
   Path : constant String := Base & "/user/alice/forum.json";
   Root : constant String := "https://far.example/p/root";
   R1   : constant String := "https://far.example/p/1";
   R2   : constant String := "https://far.example/p/2";
   R3   : constant String := "https://far.example/p/3";

   Config : Dasyure_Server_Config.Server_Config;
   M      : Marks;

   function IDs (A : String; B, C : String := "") return ID_Vectors.Vector is
      Result : ID_Vectors.Vector;

      procedure Add (ID : String) is
      begin
         if ID /= "" then
            Result.Append (To_Unbounded_String (ID));
         end if;
      end Add;
   begin
      Add (A);
      Add (B);
      Add (C);
      return Result;
   end IDs;

   function Discussion (Number : Positive) return String is
     ("https://far.example/d/" & Number'Image);
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Ada.Directories.Create_Path (Base & "/user/alice");

   Mark (Config, "alice", Root, Shown => IDs (R1), Known => IDs (R1), Now => 50);
   Check (not Ada.Directories.Exists (Path),
          "nothing is written before the forum is used");
   Check (Since (Load (Config, "alice")) = 0, "never used");

   M := Start (Config, "alice", 100);
   Check (Since (M) = 100, "first use");
   Check (Since (Start (Config, "alice", 200)) = 100, "first use is kept");

   Mark (Config, "alice", Root,
         Shown => IDs (R1, R2), Known => IDs (R1, R2, R3), Now => 110);
   M := Load (Config, "alice");
   Check (Is_Opened (M, Root) and then not Is_Opened (M, R1), "opened");
   Check (Is_Read (M, R1) and then Is_Read (M, R2)
          and then not Is_Read (M, R3), "read");

   --  A reply opened before the post it answers came was seen then.
   Check (Is_Read (M, Root), "the post a discussion was opened on is read");

   --  A second opening adds; what the discussion no longer has goes.
   Mark (Config, "alice", Root,
         Shown => IDs (R3), Known => IDs (R2, R3), Now => 120);
   M := Load (Config, "alice");
   Check (Is_Read (M, R2) and then Is_Read (M, R3)
          and then not Is_Read (M, R1), "merged and pruned");

   --  Opening one with no replies counts as opening it.
   Mark (Config, "alice", R1,
         Shown => ID_Vectors.Empty_Vector, Known => ID_Vectors.Empty_Vector,
         Now   => 125);
   Check (Is_Opened (Load (Config, "alice"), R1), "opened, no replies");

   --  500 more: the two above go, and Since moves to when the later of
   --  them was last opened, so what was read there is not new again.
   for I in 1 .. Dasyure_Forum_Helpers.Max_Discussions loop
      Mark (Config, "alice", Discussion (I),
            Shown => IDs (R1), Known => IDs (R1),
            Now   => 1_000 + Long_Long_Integer (I));
   end loop;
   M := Load (Config, "alice");
   Check (not Is_Opened (M, Root) and then not Is_Opened (M, R1),
          "the oldest are dropped");
   Check (Is_Opened (M, Discussion (1))
          and then Is_Opened (M, Discussion (Dasyure_Forum_Helpers.Max_Discussions)),
          "500 are kept");
   Check (Since (M) = 125, "what was read before does not come back as new");

   --  What is there but cannot be read, here a link to a directory, is not
   --  written over.
   Ada.Directories.Rename (Path, Path & ".kept");
   Check (GNAT.OS_Lib.Spawn
            ("/bin/ln", (new String'("-s"), new String'(Base),
                         new String'(Path))) = 0, "link the file");
   Check (Since (Start (Config, "alice", 1_900)) = 0,
          "a file not read: nothing is new, for now");
   Mark (Config, "alice", Root,
         Shown => IDs (R1), Known => IDs (R1), Now => 1_900);
   Check (GNAT.OS_Lib.Is_Symbolic_Link (Path), "a file not read is left alone");
   Ada.Directories.Delete_File (Path);
   Ada.Directories.Rename (Path & ".kept", Path);
   Check (Since (Start (Config, "alice", 1_900)) = 125,
          "read again, the marks are those of before");

   --  A damaged file reads as never used; the next Start replaces it.
   Check (Dasyure_FS.Write_Durable_Exact_Storage_File_Under
            (Base, Path, "{""since"":"), "damage the file");
   Check (Since (Load (Config, "alice")) = 0, "damaged file");
   Check (Since (Start (Config, "alice", 2_000)) = 2_000,
          "damaged file replaced");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("forum marks selftest: ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Forum_Marks_Selftest;
