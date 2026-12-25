--  The timeline grouped by discussion: which post leads, how many replies
--  there are and how many are new, for posts kept in a store of its own.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Dasyure_Forum; use Dasyure_Forum;
with Dasyure_Forum_Marks;
with Dasyure_JSON;
with Dasyure_Server_Config;
with Dasyure_Storage;

procedure Dasyure_Forum_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Far : constant String := "https://far.example/";
   Me  : constant String := "https://local.example/alice";

   Config : Dasyure_Server_Config.Server_Config;
   Hidden : Unbounded_String;  --  one author the reader does not see

   function Shown (Object : Dasyure_JSON.Value) return Boolean is
     (Dasyure_JSON.String_Field (Object, "attributedTo") /= Hidden);

   function Post (Name : String) return String is (Far & "p/" & Name);

   procedure Store
     (Name, Parent : String;
      By           : String := Far & "bob";
      Published    : String := "2026-10-15T10:00:00Z") is
   begin
      Check
        (Dasyure_Storage.Overwrite_Object
           (Config, Post (Name),
            Dasyure_JSON.Read
              ("{""id"":""" & Post (Name) & """,""type"":""Note"","
               & """attributedTo"":""" & By & ""","
               & (if Parent = "" then ""
                  else """inReplyTo"":""" & Post (Parent) & """,")
               & """content"":""x"",""published"":""" & Published & """}")),
         "store " & Name);
   end Store;

   Source  : Entry_Vectors.Vector;  --  the timeline, newest first
   Read_To : Natural := 0;          --  how much of it was handed out

   procedure Next
     (Limit : Positive; Entries : out Entry_Vectors.Vector; More : out Boolean)
   is
   begin
      Entries.Clear;
      while Natural (Entries.Length) < Limit
        and then Read_To < Natural (Source.Length)
      loop
         Read_To := Read_To + 1;
         Entries.Append (Source (Read_To));
      end loop;
      More := Read_To < Natural (Source.Length);
   end Next;

   procedure Add (Name : String; Boosted_By : String := "") is
   begin
      Source.Append
        (Entry_Item'(URI        => To_Unbounded_String (Post (Name)),
                     Boosted_By => To_Unbounded_String (Boosted_By)));
   end Add;

   procedure Timeline (Names : String) is
      From : Positive := Names'First;
   begin
      Source.Clear;
      Read_To := 0;
      while From <= Names'Last loop
         declare
            Blank : constant Natural :=
              Ada.Strings.Fixed.Index (Names, " ", From);
            To : constant Natural :=
              (if Blank = 0 then Names'Last else Blank - 1);
         begin
            Add (Names (From .. To));
            From := To + 2;
         end;
      end loop;
   end Timeline;

   Items : Discussion_Vectors.Vector;
   More  : Boolean;

   procedure Collect (Answered : Boolean := False) is
   begin
      Dasyure_Forum.Collect
        (Config, Me, Dasyure_Forum_Marks.Load (Config, "alice"),
         Shown'Access, Next'Access, Items, More, Answered);
   end Collect;

   function Image (Number : Natural) return String is
     (Ada.Strings.Fixed.Trim (Number'Image, Ada.Strings.Left));

   --  "A:2:0:C": lead, replies, new, last reply; "+" when there are more.
   function Row (Index : Positive) return String is
     (if Index > Natural (Items.Length) then "none"
      else To_String (Items (Index).Lead) & ":" & Image (Items (Index).Replies)
        & (if Items (Index).More then "+" else "")
        & ":" & Image (Items (Index).New_Count)
        & ":" & To_String (Items (Index).Last_Reply));

   procedure Check_Row (Index : Positive; Lead, Rest, Last, Label : String) is
      Expected : constant String :=
        Post (Lead) & ":" & Rest & ":" & (if Last = "" then "" else Post (Last));
   begin
      Check (Row (Index) = Expected,
             Label & ": " & Row (Index) & " instead of " & Expected);
   end Check_Row;

   function Only (Name : String) return Dasyure_Forum_Marks.ID_Vectors.Vector
   is
      Result : Dasyure_Forum_Marks.ID_Vectors.Vector;
   begin
      Result.Append (To_Unbounded_String (Post (Name)));
      return Result;
   end Only;
begin
   Config.Basedir := To_Unbounded_String (Ada.Command_Line.Argument (1));
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Ada.Directories.Create_Path
     (Ada.Command_Line.Argument (1) & "/user/alice");

   Store ("A", "");
   Store ("B", "A", By => Far & "carol", Published => "2026-10-15T11:00:00Z");
   Store ("C", "B", By => Far & "dan", Published => "2026-10-15T12:00:00Z");
   Store ("D", "");

   Timeline ("C B A");
   Collect;
   Check (Natural (Items.Length) = 1 and then not More, "one discussion");
   Check_Row (1, "A", "2:0", "C", "a root and two replies, forum never used");

   Timeline ("D C");
   Collect;
   Check_Row (1, "D", "0:0", "", "a post with no replies, on top");
   Check_Row (2, "A", "2:0", "C", "a reply brings its discussion");

   Store ("E", "missing");
   Timeline ("E");
   Collect;
   Check_Row (1, "E", "0:0", "", "the parent is not here");

   Store ("F", "G");
   Store ("G", "F");
   Timeline ("F G");
   Collect;
   Check (Natural (Items.Length) = 1
          and then To_String (Items (1).Lead) in Post ("F") | Post ("G")
          and then Items (1).Replies = 1,
          "two posts that answer each other: " & Row (1));

   Check (Dasyure_Forum.Lead_Of (Config, Post ("F"), Shown'Access)
            = Dasyure_Forum.Lead_Of (Config, Post ("G"), Shown'Access),
          "a ring has one lead, wherever it is entered");

   --  One author the reader does not see.
   Hidden := To_Unbounded_String (Far & "carol");
   Timeline ("C B");
   Collect;
   Check (Natural (Items.Length) = 1, "blocked in the middle: one discussion");
   Check_Row (1, "A", "1:0", "C", "blocked in the middle");
   Hidden := To_Unbounded_String (Far & "bob");
   Timeline ("C");
   Collect;
   Check_Row (1, "B", "1:0", "C", "blocked at the root");
   Timeline ("A");
   Collect;
   Check (Items.Is_Empty, "a blocked post alone gives no row");
   Hidden := Null_Unbounded_String;

   Timeline ("gone D");
   Collect;
   Check (Natural (Items.Length) = 1, "a post no longer here gives no row");

   Source.Clear;
   Read_To := 0;
   Add ("A", Boosted_By => Far & "erin");
   Collect;
   Check (not Items.Is_Empty
          and then Items (1).Boosted_By = Far & "erin", "a boost says whose");

   Source.Clear;
   Read_To := 0;
   Add ("C", Boosted_By => Far & "erin");
   Collect;
   Check (Natural (Items.Length) = 1
          and then To_String (Items (1).Lead) = Post ("A")
          and then Items (1).Boosted_By = "",
          "a boost of a reply is not a boost of the post on the row");

   --  More replies than are counted.
   Store ("H", "");
   for I in 1 .. 50 loop
      Store ("H" & Image (I), "H");
   end loop;
   Timeline ("H");
   Collect;
   Check (Items (1).Replies = 50 and then not Items (1).More, "50 replies");
   Store ("H51", "H");
   Timeline ("H");
   Collect;
   Check (Items (1).Replies = 50 and then Items (1).More, "51 replies");

   --  A date in the future is no reason to be the last reply.
   Store ("I", "");
   Store ("I1", "I", Published => "2099-01-01T00:00:00Z");
   Store ("I2", "I", Published => "2026-10-15T11:00:00Z");
   Store ("I3", "I", Published => "yesterday");
   Timeline ("I");
   Collect;
   Check_Row (1, "I", "3:0", "I2", "dates in the future or unreadable");

   --  New replies: the forum was first used on 2026-10-15 at 11:30.
   declare
      Started : constant Dasyure_Forum_Marks.Marks :=
        Dasyure_Forum_Marks.Start (Config, "alice", 1_792_063_800);
      pragma Unreferenced (Started);
   begin
      Timeline ("C");
      Collect;
      Check_Row (1, "A", "2:1", "C", "never opened: after the first use only");

      Dasyure_Forum_Marks.Mark
        (Config, "alice", Post ("A"), Shown => Only ("C"),
         Known => Dasyure_Forum.Replies_Of (Config, Post ("A"), Shown'Access),
         Now   => 1_792_070_000);
      Timeline ("C");
      Collect;
      Check_Row (1, "A", "2:1", "C", "opened: B was not shown");

      Store ("B2", "A", By => Me, Published => "2026-10-15T13:00:00Z");
      Timeline ("C");
      Collect;
      Check_Row (1, "A", "3:1", "B2", "one's own reply is not new");
   end;

   Check (Dasyure_Forum.Lead_Of (Config, Post ("C"), Shown'Access) = Post ("A"),
          "the lead of a reply");
   Check (Natural (Dasyure_Forum.Replies_Of
            (Config, Post ("A"), Shown'Access).Length) = 3,
          "the replies of a discussion");

   --  Pages: 20 discussions each, nothing lost and nothing twice.
   Source.Clear;
   Read_To := 0;
   for I in 1 .. 25 loop
      Store ("S" & Image (I), "");
      Add ("S" & Image (I));
   end loop;
   Collect;
   Check (Natural (Items.Length) = 20 and then More, "first page");
   Collect;
   Check (Natural (Items.Length) = 5 and then not More, "second page");
   Check_Row (1, "S21", "0:0", "", "the second page goes on from the first");

   --  Only with replies: a page is filled with what is left, and the
   --  reader's own discussions stay.
   Source.Clear;
   Read_To := 0;
   Add ("S1");
   Store ("Mine", "", By => Me);
   Add ("Mine");
   for I in 2 .. 25 loop
      Add ("S" & Image (I));
   end loop;
   Add ("A");
   Collect (Answered => True);
   Check (Natural (Items.Length) = 2 and then not More,
          "only with replies:" & Items.Length'Image & " rows");
   Check_Row (1, "Mine", "0:0", "", "one's own, not answered yet");
   Check (Items.Last_Index = 2
          and then To_String (Items (2).Lead) = Post ("A"),
          "one with replies, past a page of others");

   --  One discussion that fills the timeline ends the page all the same.
   Source.Clear;
   Read_To := 0;
   for I in 1 .. 300 loop
      Add ("A");
   end loop;
   Collect;
   Check (Natural (Items.Length) = 1 and then More and then Read_To = 200,
          "200 entries at most:" & Read_To'Image);

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("forum selftest: ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Forum_Selftest;
