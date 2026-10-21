--  The remote policy table: the harsher rule wins number by number, a
--  row comes back as it was written, and its numbers come from the
--  reason unless somebody set them.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_Policy_Reasons;
with Stabbypossum_Remote_Policy; use Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Rows; use Stabbypossum_Remote_Policy_Rows;

procedure Stabbypossum_Remote_Policy_Selftest is

   package Reasons renames Stabbypossum_Policy_Reasons;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL " & Label);
      end if;
   end Check;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count >= 1
      then Ada.Command_Line.Argument (1)
      else Ada.Directories.Compose
        (Ada.Directories.Compose (Ada.Directories.Current_Directory, "obj"),
         "remote-policy-selftest-root"));

   Spam     : constant Limit := Reasons.Weights (Reasons.Spam);
   Trolling : constant Limit := Reasons.Weights (Reasons.Trolling);
   Both     : constant Limit := Harsher (Trolling, Spam);

   Users : constant String := User_Table (Base, "bob");
   Actor : constant String := "https://example.org/users/troll";
   Found : Row;
   Seen  : Natural := 0;

   procedure Count (Item : Row) is
   begin
      Seen := Seen + 1;
      Check (To_String (Item.Target) = Actor, "scan target");
   end Count;

begin
   if Ada.Directories.Exists (Base) then
      Ada.Directories.Delete_Tree (Base);
   end if;
   Ada.Directories.Create_Path (Base);

   --  10 a week is fewer than 3 a day; 10 days is longer than 96 hours.
   Check (Both.Latency = 10 * Reasons.Day, "longer latency wins");
   Check (Both.Maximum = 10 and then Both.Per = Per_Week,
          "lower rate wins over the same period");
   Check (Harsher (No_Penalty, Trolling) = Trolling, "no penalty loses to anything");
   Check (For_Instance ((Latency => 0, Maximum => 0, Per => Per_Day)).Latency
            = Max_Latency_Seconds,
          "instance maximum 0 brings 30 days");
   Check (not Over_Maximum (Trolling, 2) and then Over_Maximum (Trolling, 3),
          "the fourth message of a trolling day is over");

   Check (not Find (Base, Users, Actor, Found), "no row yet");
   Check (Save (Base, Users,
                (Target => To_Unbounded_String (Actor),
                 Reason => To_Unbounded_String ("trolling"),
                 Origin => To_Unbounded_String ("hand"),
                 others => <>)),
          "save");
   Check (Find (Base, Users, Actor, Found), "found");
   Check (Effective (Found, Instance => False) = Trolling,
          "numbers come from the reason");

   Found.Has_Values := True;
   Found.Values := (Latency => 7 * Reasons.Day, Maximum => 2, Per => Per_Day);
   Check (Save (Base, Users, Found), "save by hand");
   Check (Find (Base, Users, Actor, Found)
            and then Effective (Found, Instance => False) = Found.Values
            and then Found.Values.Maximum = 2,
          "numbers set by hand come back");

   Found.Resurrected := True;
   Check (Save (Base, Users, Found), "save resurrected");
   Check (Find (Base, Users, Actor, Found)
            and then Effective (Found, Instance => False) = No_Penalty,
          "resurrected has no penalty");

   Check (Scan (Base, Users, Count'Access) and then Seen = 1, "scan");

   Found.Has_Values := False;
   Found.Resurrected := False;
   Found.Reason := To_Unbounded_String ("no such reason");
   Check (Save (Base, Users, Found)
            and then Find (Base, Users, Actor, Found)
            and then Effective (Found, Instance => False)
                       = Reasons.Weights (Reasons.Block),
          "an unreadable reason is a block");

   Found.Reason := To_Unbounded_String ("client mute");
   Check (Save (Base, Users, Found)
            and then Find (Base, Users, Actor, Found)
            and then Effective (Found, Instance => False)
                       = (Latency => 30 * Reasons.Day, Maximum => 0,
                          Per => Per_Day),
          "a mute from a client app is 30 days and 0");

   Check (Remove (Base, Users, Actor)
            and then not Find (Base, Users, Actor, Found),
          "removed by hand");

   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("remote policy selftest ok");
   end if;
end Stabbypossum_Remote_Policy_Selftest;
