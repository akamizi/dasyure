--  The posts a user chose for their gallery, as user/<uid>/gallery/ keeps
--  them.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;

with Dasyure_FS;
with Dasyure_Gallery; use Dasyure_Gallery;
with Dasyure_Server_Config;

procedure Dasyure_Gallery_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Base : constant String := Ada.Command_Line.Argument (1);
   Far  : constant String := "https://far.example/p/";

   Config : Dasyure_Server_Config.Server_Config;

   function Listed (UID : String) return Item_Vectors.Vector is
      Items    : Item_Vectors.Vector;
      Complete : Boolean;
   begin
      List (Config, UID, Items, Complete);
      Check (Complete, "the folder of " & UID & " is read whole");
      return Items;
   end Listed;

   --  The last letters of the ids, in order.
   function Order (Items : Item_Vectors.Vector) return String is
      Result : Unbounded_String;
   begin
      for One of Items loop
         Append (Result, Element (One.ID, Length (One.ID)));
      end loop;
      return To_String (Result);
   end Order;

   function File_Of (UID, ID : String) return String is
     (Base & "/user/" & UID & "/gallery/" & GNAT.MD5.Digest (ID) & ".json");

   A : constant String := Far & "A";
   B : constant String := Far & "B";
   C : constant String := Far & "C";
   D : constant String := Far & "D";

   Items : Item_Vectors.Vector;
   Mark  : Unbounded_String;
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Ada.Directories.Create_Path (Base & "/user/anna");
   Ada.Directories.Create_Path (Base & "/user/bruno");

   Check (not Contains (Config, "anna", A), "nothing chosen yet");
   Check (Listed ("anna").Is_Empty, "no folder, an empty gallery");

   Check (Add (Config, "anna", A, 1_000, 9_000), "add");
   Check (Contains (Config, "anna", A), "chosen");
   Check (not Contains (Config, "bruno", A), "each user has their own");
   Check (Listed ("bruno").Is_Empty, "and their own list");
   Check (Add (Config, "anna", A, 2_000, 9_500), "adding twice is fine");
   Items := Listed ("anna");
   Check (Order (Items) = "A" and then Items (1).Published = 1_000,
          "listed once, with the first date");
   Check (To_String (Items (1).ID) = A
          and then Items (1).MD5 = GNAT.MD5.Digest (A), "its names");

   Check (Add (Config, "anna", B, 3_000, 9_000), "a newer post");
   Check (Order (Listed ("anna")) = "BA", "newest published first");
   Check (Add (Config, "anna", C, 0, 2_000), "no date");
   Check (Add (Config, "anna", D, 99_999, 2_500), "a date in the future");
   Items := Listed ("anna");
   Check (Order (Items) = "BDCA", "the date of choosing stands in");

   --  Paging: the post the cursor names is removed in between.
   Mark := To_Unbounded_String (Cursor_Of (Items (2)));
   Check (First_After (Items, To_String (Mark)) = 3, "after the second");
   Check (Remove (Config, "anna", D), "remove");
   Check (not Contains (Config, "anna", D), "removed");
   Check (Remove (Config, "anna", D), "removing twice is fine");
   Items := Listed ("anna");
   Check (Order (Items) = "BCA", "without the one removed");
   Check (First_After (Items, To_String (Mark)) = 2, "none skipped");
   Check (First_After (Items, Cursor_Of (Items.Last_Element)) = 4, "the end");
   Check (First_After (Items, "nonsense") = 0
          and then First_After (Items, "") = 0
          and then First_After (Items, "12-") = 0
          and then First_After (Items, "-" & GNAT.MD5.Digest (A)) = 0
          and then First_After (Items, "1x-" & GNAT.MD5.Digest (A)) = 0
          and then First_After
            (Items, "99999999999999999999999-" & GNAT.MD5.Digest (A)) = 0,
          "a cursor nobody gave");

   --  The same date: one order, and each comes once.
   for Letter of String'("XYZ") loop
      Check (Add (Config, "bruno", Far & Letter, 5_000, 9_000), "same date");
   end loop;
   declare
      Whole : constant String := Order (Listed ("bruno"));
      Pages : Unbounded_String;
      Next  : Natural := 1;
   begin
      loop
         Items := Listed ("bruno");
         exit when Next = 0 or else Next > Items.Last_Index;
         Append (Pages, Element (Items (Next).ID, Length (Items (Next).ID)));
         Next := First_After (Items, Cursor_Of (Items (Next)));
      end loop;
      Check (Whole'Length = 3 and then To_String (Pages) = Whole,
             "one at a time, each once: " & Whole & " " & To_String (Pages));
   end;

   --  A damaged file, or one that is not an entry, is left where it is.
   Check (Dasyure_FS.Write_Durable_Exact_Storage_File_Under
            (Base, File_Of ("anna", B), "{""id"":"), "damage a file");
   Check (Dasyure_FS.Write_Durable_Exact_Storage_File_Under
            (Base, Base & "/user/anna/gallery/notes.txt", "x"), "a stray one");
   Check (Order (Listed ("anna")) = "CA", "a damaged file is skipped");
   Check (Ada.Directories.Exists (File_Of ("anna", B)), "and kept");
   Check (Add (Config, "anna", B, 3_000, 9_000), "chosen again");
   Check (Order (Listed ("anna")) = "BCA", "and mended");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("gallery selftest: ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Gallery_Selftest;
