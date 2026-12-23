--  The rules of the forum view: a discussion's title, which of its replies
--  are new, and how much of the timeline a page reads.
package Dasyure_Forum_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Entries       : constant := 200;  --  timeline entries read for a page
   Page_Size         : constant := 20;   --  discussions on a page
   Max_Climb         : constant := 100;  --  steps from a reply to the first post
   Max_Walk          : constant := 200;  --  replies visited in a discussion
   Max_Shown_Replies : constant := 50;   --  "50+" beyond
   Max_Discussions   : constant := 500;  --  remembered as opened, for a user
   Max_Title         : constant := 120;  --  bytes, before the "..."

   --  What a post without text shows.
   type Media_Kind is (None, Image, Video, Audio, Poll);

   --  The content warning, else the first line of HTML that has text, else
   --  what the post shows, else "Post".  Plain text in UTF-8, to be
   --  escaped wherever it is put into HTML.
   function Title_Of
     (Warning, HTML : String; Media : Media_Kind) return String
   with
     Global => null,
     Post   => Title_Of'Result'Length in 1 .. Max_Title + 3;

   --  In a discussion opened before, every reply not shown yet is new,
   --  even an old one that came late; in the others, what was published
   --  after the forum was first used.  Since = 0: it never was.
   function Is_New
     (By_Reader, Read, Opened : Boolean;
      Published, Since        : Long_Long_Integer) return Boolean is
     (Since /= 0
      and then not By_Reader
      and then not Read
      and then (Opened or else Published > Since))
   with Global => null;

   --  How many entries to read next, with Found discussions on the page
   --  and Scanned entries read; 0 ends the page.  Never more than the page
   --  still takes, so that no discussion is read and left out.
   function Next_Window (Found, Scanned : Natural) return Natural is
     (if Found >= Page_Size or else Scanned >= Max_Entries then 0
      else Natural'Min (Page_Size - Found, Max_Entries - Scanned))
   with
     Global => null,
     Post   => Next_Window'Result <= Page_Size;
end Dasyure_Forum_Helpers;
