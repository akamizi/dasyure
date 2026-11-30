--  A page built with Stabbypossum_Page leaves its task's secondary stack
--  small whatever its size; the same page made as one String takes its
--  whole size there, for good.  Each in a task of its own, so each starts
--  with an empty secondary stack, measured by its high-water mark.

with Ada.Command_Line;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.Secondary_Stack_Info;

with Stabbypossum_HTTP_Response;
with Stabbypossum_Page;

procedure Stabbypossum_Page_Selftest is
   Size  : constant := 4 * 2 ** 20;
   Piece : constant String (1 .. 1024) := (others => 'x');
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   protected Results is
      procedure Put (Built, Joined, Length : Long_Long_Integer);
      function Built return Long_Long_Integer;
      function Joined return Long_Long_Integer;
      function Length return Long_Long_Integer;
   private
      B, J, L : Long_Long_Integer := -1;
   end Results;

   protected body Results is
      procedure Put (Built, Joined, Length : Long_Long_Integer) is
      begin
         if Built >= 0 then B := Built; end if;
         if Joined >= 0 then J := Joined; end if;
         if Length >= 0 then L := Length; end if;
      end Put;
      function Built return Long_Long_Integer is (B);
      function Joined return Long_Long_Integer is (J);
      function Length return Long_Long_Integer is (L);
   end Results;

   --  The page as one String, the way the Stats page was returned before:
   --  built on the heap, handed back with To_String.
   function Joined return String is
      Text : Ada.Strings.Unbounded.Unbounded_String;
   begin
      for Index in 1 .. Size / Piece'Length loop
         Ada.Strings.Unbounded.Append (Text, Piece);
      end loop;
      return Ada.Strings.Unbounded.To_String (Text);
   end Joined;

   procedure Run is
   task With_Page;
   task body With_Page is
      Page : Stabbypossum_Page.Page;
   begin
      for Index in 1 .. Size / Piece'Length loop
         Stabbypossum_Page.Add (Page, Piece);
      end loop;
      declare
         Reply : constant Stabbypossum_HTTP_Response.Data :=
           Stabbypossum_Page.Respond (Page, "text/html");
      begin
         Results.Put
           (Built  => GNAT.Secondary_Stack_Info.SS_Get_Max,
            Joined => -1,
            Length => Long_Long_Integer
              (Stabbypossum_HTTP_Response.Content_Length (Reply)));
      end;
   end With_Page;

   task As_String;
   task body As_String is
      Text : constant String := Joined;
   begin
      Results.Put (-1, GNAT.Secondary_Stack_Info.SS_Get_Max, -1);
      if Text'Length /= Size then
         Results.Put (-1, -1, -1);
      end if;
   end As_String;
   begin
      null;   --  Run returns once both tasks are done.
   end Run;

begin
   Run;
   Check (Results.Length = Size, "the page holds all its text:" & Results.Length'Image);
   Check (Results.Built < 64 * 1024,
          "a 4 MiB page leaves the secondary stack small:" & Results.Built'Image);
   Check (Results.Joined >= Size,
          "the same page as one String takes its size there:" & Results.Joined'Image);
   if Failures = 0 then
      Ada.Text_IO.Put_Line ("page selftest ok: built" & Results.Built'Image
                            & " B, as a String" & Results.Joined'Image & " B");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Page_Selftest;
