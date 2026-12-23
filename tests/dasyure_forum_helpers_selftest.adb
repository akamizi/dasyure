--  The rules of the forum view: a discussion's title, which replies are
--  new, and how much of the timeline a page reads.

with Ada.Command_Line;
with Ada.Text_IO;

with Dasyure_Forum_Helpers; use Dasyure_Forum_Helpers;

procedure Dasyure_Forum_Helpers_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   procedure Check_Title
     (Warning, HTML : String; Media : Media_Kind; Expected, Label : String)
   is
      Found : constant String := Title_Of (Warning, HTML, Media);
   begin
      Check (Found = Expected,
             "title, " & Label & ": """ & Found & """");
   end Check_Title;

   E_Grave  : constant String := Character'Val (16#C3#) & Character'Val (16#A8#);
   Ellipsis : constant String :=
     Character'Val (16#E2#) & Character'Val (16#80#) & Character'Val (16#A6#);

   function Repeated (Count : Positive; Text : String) return String is
      Result : String (1 .. Count * Text'Length);
   begin
      for I in 0 .. Count - 1 loop
         Result (I * Text'Length + 1 .. (I + 1) * Text'Length) := Text;
      end loop;
      return Result;
   end Repeated;
begin
   Check_Title ("Spoiler", "<p>Text</p>", None, "Spoiler", "the warning first");
   Check_Title ("  ", "<p>Text</p>", None, "Text", "a blank warning is none");
   Check_Title ("", "<p>First</p><p>Second</p>", None, "First", "first paragraph");
   Check_Title ("", "One<br>Two", None, "One", "first line");
   Check_Title ("", "One<BR/>Two", None, "One", "first line, capitals");
   Check_Title ("", "<p><br>  </p><p>A &amp; B</p>", None, "A & B",
                "empty lines skipped, entities read");
   Check_Title ("", "<p>&lt;b&gt; &#39;x&#39;&nbsp;y</p>", None, "<b> 'x' y",
                "escaped markup is text");
   Check_Title ("", "<p>&nbsp;</p><p>After</p>", None, "After",
                "a line of blanks only is empty");
   Check_Title
     ("", "<p>Hi <a href=""https://x.example/"">@<span>bob</span></a>,"
      & ASCII.LF & " there</p>", None, "Hi @bob, there", "tags skipped");
   Check_Title ("", "<h1>Head</h1><p>Text</p>", None, "Head", "a heading");
   Check_Title ("", "<ul><li>One</li><li>Two</li></ul>", None, "One", "a list");
   Check_Title ("", "<b>bold</b>ly", None, "boldly", "a tag inside a word");
   Check_Title ("", "", Image, "Image", "no text, a picture");
   Check_Title ("", "<p></p>", Video, "Video", "no text, a video");
   Check_Title ("", "", Audio, "Audio", "no text, a sound");
   Check_Title ("", "", Poll, "Poll", "no text, a poll");
   Check_Title ("", "", None, "Post", "nothing at all");
   Check_Title ("", "plain, no markup", None, "plain, no markup", "bare text");
   Check_Title ("", "<p>cut <a href=""x", None, "cut", "a tag never closed");

   Check_Title ("", Repeated (60, E_Grave), None, Repeated (60, E_Grave),
                "120 bytes are not cut");
   Check_Title ("", Repeated (200, E_Grave), None,
                Repeated (60, E_Grave) & Ellipsis, "long");
   Check_Title ("", "a" & Repeated (200, E_Grave), None,
                "a" & Repeated (59, E_Grave) & Ellipsis,
                "never cut inside a letter");
   Check_Title (Repeated (200, E_Grave), "", None,
                Repeated (60, E_Grave) & Ellipsis, "long warning");
   Check (Title_Of ("", Repeated (20_000, "word "), None)'Length
            in 1 .. Max_Title + 3, "a very long post");

   Check (not Is_New (True, False, True, 20, 10), "one's own reply is not new");
   Check (not Is_New (False, True, True, 20, 10), "a reply read is not new");
   Check (Is_New (False, False, True, 5, 10), "opened: a late old reply is new");
   Check (Is_New (False, False, False, 20, 10),
          "never opened: new after the first use");
   Check (not Is_New (False, False, False, 5, 10),
          "never opened: not new before the first use");
   Check (not Is_New (False, False, False, 20, 0), "the forum was never used");

   Check (Next_Window (0, 0) = 20, "the first window");
   Check (Next_Window (15, 60) = 5, "no more than the page still takes");
   Check (Next_Window (3, 195) = 5, "no more than 200 entries");
   Check (Next_Window (20, 60) = 0, "the page is full");
   Check (Next_Window (3, 200) = 0, "200 entries were read");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("forum helpers selftest: ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Forum_Helpers_Selftest;
