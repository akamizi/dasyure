--  The reputation file keeps who said what, not how many said it, and
--  the reason is entirely in the undo.  A reader who leaves five
--  dislikes and takes one back is still one of the voices that count
--  towards breadth; a reader who takes back the last one is not.  A
--  pair of totals cannot tell those apart, so this test is about the
--  boundary between them and about nothing else.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Text_IO;

with Ada.Strings.Unbounded;

with Dasyure_Instance_Reputation;
with Dasyure_Server_Config;
with Dasyure_Tarpit_Policy;

procedure Dasyure_Instance_Reputation_Selftest is

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL " & Label);
      end if;
   end Check;

   Base : constant String :=
     Ada.Directories.Compose
       (Ada.Directories.Compose (Ada.Directories.Current_Directory, "obj"),
        "reputation-selftest-root");

   Host : constant String := "trolls.example";

   function Cast
     (UID  : String;
      Kind : Dasyure_Instance_Reputation.Vote_Kind;
      Undo : Boolean := False) return Boolean
   is (Dasyure_Instance_Reputation.Vote (Base, Host, UID, Kind, Undo));

   function Look return Dasyure_Tarpit_Policy.Sender_Standing is
     (Dasyure_Instance_Reputation.Standing (Base, Host, 20, False));

begin
   if Ada.Directories.Exists (Base) then
      Ada.Directories.Delete_Tree (Base);
   end if;
   Ada.Directories.Create_Path (Base);

   --  A host nobody has touched has no opinion attached to it, and the
   --  tarpit that reads it delays nothing.
   Check (Look.Likes = 0 and then Look.Dislikes = 0, "unknown host is blank");
   Check (Look.Dislike_Voters = 0, "unknown host has no voters");
   Check
     (Dasyure_Tarpit_Policy.Next_Delay_Seconds (Look, 0) = 0,
      "unknown host is not delayed");

   --  Three people react: uriel twice against and once for, ada once
   --  against, bob once for.
   Check (Cast ("uriel", Dasyure_Instance_Reputation.Disliked), "d1");
   Check (Cast ("uriel", Dasyure_Instance_Reputation.Disliked), "d2");
   Check (Cast ("uriel", Dasyure_Instance_Reputation.Liked), "l1");
   Check (Cast ("ada", Dasyure_Instance_Reputation.Disliked), "d3");
   Check (Cast ("bob", Dasyure_Instance_Reputation.Liked), "l2");

   Check (Look.Dislikes = 3, "three dislikes counted");
   Check (Look.Likes = 2, "two likes counted");
   Check (Look.Dislike_Voters = 2, "two people objected, not three votes");

   --  uriel takes one dislike back.  The count falls, the person does
   --  not: they still object, just less.
   Check
     (Cast ("uriel", Dasyure_Instance_Reputation.Disliked, Undo => True),
      "undo one");
   Check (Look.Dislikes = 2, "one fewer dislike");
   Check (Look.Dislike_Voters = 2, "still two people");

   --  uriel takes the last one back.  Now they are gone from the count
   --  of voices, which is what breadth is made of.
   Check
     (Cast ("uriel", Dasyure_Instance_Reputation.Disliked, Undo => True),
      "undo the last");
   Check (Look.Dislikes = 1, "one dislike left");
   Check (Look.Dislike_Voters = 1, "one person left");

   --  Undoing what is not there is not an error: it asks for a state
   --  that already holds.
   Check
     (Cast ("uriel", Dasyure_Instance_Reputation.Disliked, Undo => True),
      "undo of nothing succeeds");
   Check (Look.Dislikes = 1, "undo of nothing changes nothing");
   Check (Look.Dislike_Voters = 1, "undo of nothing removes nobody");

   --  Likes undo the same way and do not disturb the other axis.
   Check
     (Cast ("bob", Dasyure_Instance_Reputation.Liked, Undo => True),
      "undo a like");
   Check (Look.Likes = 1, "one like left");
   Check (Look.Dislikes = 1, "dislikes untouched by a like undo");

   --  Everything back to nothing leaves nothing, so a host that is
   --  forgiven completely looks exactly like one never met.
   Check
     (Cast ("ada", Dasyure_Instance_Reputation.Disliked, Undo => True),
      "undo ada");
   Check
     (Cast ("uriel", Dasyure_Instance_Reputation.Liked, Undo => True),
      "undo uriel like");
   Check (Look.Likes = 0 and then Look.Dislikes = 0, "back to blank");
   Check (Look.Dislike_Voters = 0, "no voices left");

   --  A pile-on by one reader is not a pile-on.  Twenty dislikes from
   --  a single person on a twenty-person instance score four fifths
   --  and cost the other nineteen nothing.
   for I in 1 .. 40 loop
      Check (Cast ("uriel", Dasyure_Instance_Reputation.Disliked), "bulk");
   end loop;
   Check (Look.Dislikes = 40, "forty dislikes");
   Check (Look.Dislike_Voters = 1, "from one person");
   Check
     (Dasyure_Tarpit_Policy.Shit (Look) >
        Dasyure_Tarpit_Policy.Neutral_Basis_Points,
      "the score itself is bad");
   Check
     (Dasyure_Tarpit_Policy.Next_Delay_Seconds (Look, 0) = 0,
      "and still nobody is delayed");

   --  Two more people join and the same evidence now counts.
   Check (Cast ("ada", Dasyure_Instance_Reputation.Disliked), "ada joins");
   Check (Cast ("bob", Dasyure_Instance_Reputation.Disliked), "bob joins");
   Check (Look.Dislike_Voters = 3, "three voices");
   Check
     (Dasyure_Tarpit_Policy.Next_Delay_Seconds (Look, 0) > 0,
      "three people are enough");
   Check
     (Dasyure_Tarpit_Policy.Next_Delay_Seconds (Look, 0) <=
        Dasyure_Tarpit_Policy.Max_Hold_Seconds,
      "and never past the term");

   --  The rebuild runs once and says so.  Guarded by a marker and not
   --  by the directory existing, because an ordinary vote creates the
   --  directory too -- and one vote arriving before the first restart
   --  would otherwise make an instance look migrated while the rest of
   --  its history stayed unread.
   declare
      Config : Dasyure_Server_Config.Server_Config;
      Hosts  : Natural;
   begin
      Config.Basedir :=
        Ada.Strings.Unbounded.To_Unbounded_String (Base);
      Config.Host :=
        Ada.Strings.Unbounded.To_Unbounded_String ("local.example");

      Check
        (Dasyure_Instance_Reputation.Rebuild_Needed (Config),
         "a fresh base needs rebuilding");

      --  A vote creates the directory without migrating anything, and
      --  that must not be mistaken for a completed rebuild.
      Check (Cast ("uriel", Dasyure_Instance_Reputation.Disliked), "vote");
      Check
        (Dasyure_Instance_Reputation.Rebuild_Needed (Config),
         "a vote does not count as a rebuild");

      Hosts := Dasyure_Instance_Reputation.Rebuild (Config);
      Check (Hosts = 0, "nothing to rebuild from without user caches");
      Check
        (not Dasyure_Instance_Reputation.Rebuild_Needed (Config),
         "and now it is done");

      --  Idempotent: it recomputes rather than adding, so a second run
      --  is the same run.
      Hosts := Dasyure_Instance_Reputation.Rebuild (Config);
      Check
        (not Dasyure_Instance_Reputation.Rebuild_Needed (Config),
         "still done after a second pass");
   end;

   Ada.Directories.Delete_Tree (Base);

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("instance reputation selftest OK");
   else
      Ada.Text_IO.Put_Line
        ("instance reputation selftest FAILED:" & Failures'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Instance_Reputation_Selftest;
