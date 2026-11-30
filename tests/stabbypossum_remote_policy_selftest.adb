--  The remote policy table: the harsher rule wins number by number, a
--  row comes back as it was written, and its numbers are its flag's, one
--  of the five (doc/flags-five-levels.md); a row of before is read, and
--  moved at start, as the nearest of the five.

with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;

with Stabbypossum_Flag_Notice;
with Stabbypossum_FS;
with Stabbypossum_Policy_Levels; use Stabbypossum_Policy_Levels;
with Stabbypossum_Remote_Policy_Convert;
with Stabbypossum_Server_Config;
with Stabbypossum_Remote_Policy; use Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Rows; use Stabbypossum_Remote_Policy_Rows;

with Stabbypossum_JSON;
with Stabbypossum_Remote_Policy_Gate;
with Stabbypossum_Spool_Envelope_Helpers;
procedure Stabbypossum_Remote_Policy_Selftest is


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

   --  Two rules of before, as numbers.
   Spam     : constant Limit := (10 * Day, 10, Per_Week, Day);
   Trolling : constant Limit := (96 * Hour, 3, Per_Day, Day);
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
   --  tarpit files by the minute and takes the running minute as due: an
   --  hour held must be filed in a minute that has not begun, or the
   --  payload comes back at once and turns until the minute ends.
   declare
      package G renames Stabbypossum_Remote_Policy_Gate;
      M : constant Long_Long_Integer := G.Minute_Us;
      Never_Early : Boolean := True;
   begin
      Check (G.Tarpit_Due (M) = M and then G.Tarpit_Due (M + 1) = 2 * M
               and then G.Tarpit_Due (2 * M - 1) = 2 * M
               and then G.Tarpit_Due (0) = M,
             "tarpit due rounded up to a whole minute");
      for Now_S in 0 .. 179 loop
         for Ahead in 1 .. 90 loop
            declare
               Now_Us : constant Long_Long_Integer :=
                 Long_Long_Integer (Now_S) * 1_000_000 + 500_000;
               Until_Us : constant Long_Long_Integer :=
                 Now_Us + Long_Long_Integer (Ahead) * 1_000_000;
               Due : constant Long_Long_Integer := G.Tarpit_Due (Until_Us);
            begin
               Never_Early := Never_Early and then Due >= Until_Us
                 and then Due / M > Now_Us / M;
            end;
         end loop;
      end loop;
      Check (Never_Early,
             "a payload held for a later hour is filed in a minute not yet begun");
   end;
   if Ada.Directories.Exists (Base) then
      Ada.Directories.Delete_Tree (Base);
   end if;
   Ada.Directories.Create_Path (Base);

   --  10 a week is fewer than 3 a day; 10 days is longer than 96 hours.
   Check (Both.Latency = 10 * Day, "longer latency wins");
   Check (Both.Maximum = 10 and then Both.Per = Per_Week,
          "lower rate wins over the same period");
   Check (Harsher (No_Penalty, Trolling) = Trolling, "no penalty loses to anything");
   Check (For_Instance ((Latency => 0, Maximum => 0, Per => Per_Day, Expiry => 0)).Latency
            = Max_Latency_Seconds,
          "instance maximum 0 brings 30 days");
   Check (not Over_Maximum (Trolling, 2) and then Over_Maximum (Trolling, 3),
          "the fourth message of a trolling day is over");

   Check (not Find (Base, Users, Actor, Found), "no row yet");
   Check (Save (Base, Users,
                (Target => To_Unbounded_String (Actor),
                 Level  => Chill,
                 Origin => To_Unbounded_String ("hand"),
                 others => <>)),
          "save");
   Check (Find (Base, Users, Actor, Found)
            and then Found.Level = Chill
            and then Effective (Found, Instance => False) = Weights (Chill),
          "the numbers are the flag's");

   Found.Resurrected := True;
   Check (Save (Base, Users, Found)
            and then Find (Base, Users, Actor, Found)
            and then Effective (Found, Instance => False) = No_Penalty,
          "resurrected has no penalty");
   Check (Scan (Base, Users, Count'Access) and then Seen = 1, "scan");
   Found.Resurrected := False;
   Found.Purge := True;
   --  Purge goes with None only: on Chill it is read as Chill alone.
   Check (Save (Base, Users, Found)
            and then Find (Base, Users, Actor, Found)
            and then not Found.Purge
            and then not Is_Block (Found, Instance => False),
          "a purge on a milder flag is read as the flag alone");
   Found.Level := None;
   Found.Purge := True;
   Check (Save (Base, Users, Found)
            and then Find (Base, Users, Actor, Found)
            and then Found.Purge
            and then Is_Block (Found, Instance => False),
          "purge with None keeps the target out");
   Check (Remove (Base, Users, Actor)
            and then not Find (Base, Users, Actor, Found),
          "removed by hand");

   --  The five, and the nearest of them.
   Check (Weights (Direct) = No_Penalty, "Direct is no penalty");
   Check (Is_Block (Weights (None)) and then not Is_Block (Weights (Slow)),
          "only None is a block");
   declare
      Item : Level;
      Known : Boolean;
   begin
      Parse ("chill", Item, Known);
      Check (Known and then Item = Chill, "a flag by its name in any case");
      Parse ("Trolling", Item, Known);
      Check (not Known, "a reason of before is no flag");
   end;
   for L in Level loop
      Check (Nearest (Weights (L)) = L, "each flag is its own nearest");
   end loop;
   Check (Nearest ((Latency => 0, Maximum => 0, Per => Per_Day, Expiry => 0))
            = None,
          "a maximum of 0 is None");
   Check (Nearest (Trolling) = Slow and then Nearest (Spam) = Slow,
          "four or ten days are nearest three");
   Check (Nearest ((Latency => 2 * Hour, Maximum => Max_Count, Per => Per_Day,
                    Expiry => Day)) = Fast,
          "two hours are nearest one");
   --  Half way between an hour and a day, and half way between their
   --  maximums (10080 and 630 per 5040 hours; 765 a month is 5355): a
   --  tie, and the harsher wins.
   Check (Nearest ((Latency => 45_000, Maximum => 765, Per => Per_Month,
                    Expiry => Day)) = Chill,
          "on a tie, the harsher");

   --  The expiry: stored with the row, a day by default, nothing when
   --  nothing passes; the shorter wins; rate stops what waited past it.
   Check (Default_Expiry (0) = 0
            and then Default_Expiry (5) = Default_Expiry_Seconds,
          "default expiry");
   Check (Harsher ((Latency => 0, Maximum => 5, Per => Per_Day,
                    Expiry => 3 * Hour),
                   (Latency => 0, Maximum => 9, Per => Per_Day,
                    Expiry => 2 * Day)).Expiry = 3 * Hour,
          "the shorter expiry wins");
   Check (At_Rate ((Latency => Hour, Maximum => 5, Per => Per_Day,
                    Expiry => Hour),
                   In_Rate => Hour, Over => True) = Stop
            and then At_Rate ((Latency => Hour, Maximum => 5,
                               Per => Per_Day, Expiry => Hour),
                              In_Rate => Hour - 1,
                              Over => True) = Hold,
          "rate stops what waited in it past its expiry");

   --  The maximum first, the latency after: a payload under a maximum
   --  goes to rate as it arrives, latency or not; once counted it waits
   --  out its latency and then passes, and is not sent to rate again.
   declare
      Flagged : constant Limit :=
        (Latency => 14 * Day, Maximum => 1, Per => Per_Week,
         Expiry => Day);
   begin
      Check (At_Validation (Flagged, Social => False, Waited => 0,
                            Counted => False) = Queue_For_Rate,
             "under a maximum, to rate at once, before its latency");
      Check (At_Validation (Flagged, Social => False, Waited => Day,
                            Counted => True) = Hold,
             "counted, its latency not over: held");
      Check (At_Validation (Flagged, Social => False,
                            Waited => 14 * Day, Counted => True) = Pass,
             "counted, its latency over: passes, not to rate again");
      Check (At_Validation ((Flagged with delta Maximum => 0), Social => False,
                            Waited => 14 * Day, Counted => True) = Stop,
             "counted, then blocked while it waited: stopped");
      Check (At_Validation ((Flagged with delta Maximum => Max_Count),
                            Social => False, Waited => 0,
                            Counted => False) = Hold,
             "no maximum: only the latency holds it");
      Check (At_Rate (Flagged, In_Rate => Day - 1, Over => True) = Hold
               and then At_Rate (Flagged, In_Rate => Day,
                                 Over => True) = Stop,
             "its window full: waits a day in rate, not fifteen");
   end;

   --  What a flag means, as the flagged side is told.
   declare
      package N renames Stabbypossum_Flag_Notice;
      Troll : constant String :=
        N.Account_Text ("@t@e.org", "@u@here", "here", "Trolling", Trolling);
      Blocked : constant String :=
        N.Account_Text ("@t@e.org", "@u@here", "here", "Client Block",
                        Weights (None));
      Rate_Only : constant String :=
        N.Instance_Text ("here", "e.org", "Flood",
                         (Latency => 0, Maximum => 7, Per => Per_Day,
                          Expiry => 0));
      function Has (Text, Part : String) return Boolean is
        (Ada.Strings.Fixed.Index (Text, Part) > 0);
   begin
      Check (Has (Troll, "@t@e.org This is an automatic notice from @u@here.")
               and then Has (Troll, "flagged your account as ""Trolling""")
               and then Has (Troll, "waits 4 days")
               and then Has (Troll, "at most 3 of your messages a day")
               and then Has (Troll, "within 1 day is dropped"),
             "the account notice says who, which flag and what it means");
      Check (Has (Blocked, "nothing you send me reaches me anymore")
               and then not Has (Blocked, "waits"),
             "a block is told as a block");
      Check (Has (Rate_Only, "flagged the whole instance e.org as ""Flood""")
               and then not Has (Rate_Only, "waits")
               and then Has (Rate_Only, "dropped at once")
               and then Has (Rate_Only, "not a request for action"),
             "the report leaves out what the rule does not do");
   end;

   --  An instance row and an account row: the instance's numbers hold,
   --  but a block on the account always does.
   declare
      Flood : constant Limit :=
        (Latency => 4 * Day, Maximum => 7, Per => Per_Day,
         Expiry => Default_Expiry_Seconds);
      Block : constant Limit := Weights (None);
   begin
      Check (Prevailing (True, Flood, True, Trolling) = Flood,
             "the instance's numbers hold over a lighter account row");
      Check (Prevailing (True, Trolling, True, Spam) = Trolling,
             "the instance's numbers hold over a harsher account row");
      Check (Is_Block (Prevailing (True, Flood, True, Block)),
             "a block on the account holds under a lighter instance row");
      Check (Prevailing (False, Flood, True, Spam) = Spam
               and then Prevailing (True, Flood, False, Spam) = Flood
               and then Prevailing (False, Flood, False, Spam) = No_Penalty,
             "one row alone, or none");
   end;


   --  The rows of before, one of each kind, moved at start to the
   --  nearest of the five; the administrator's flags go after.
   declare
      Up     : constant String := Ada.Directories.Compose (Base, "upgrade");
      Table  : constant String := Instance_Table (Up);
      Flag_Id : constant String := "0b9f3a62-6c1d-4e8a-9f20-5d7c1e4b8a31";
      Item   : Row;

      procedure Put_Row (Target, Fields : String) is
      begin
         Check (Stabbypossum_FS.Write_Text_File_Under
                  (Up, Ada.Directories.Compose
                     (Table, GNAT.MD5.Digest (Target) & ".json"),
                   "{""schema"":1,""target"":""" & Target & """," & Fields
                   & ",""resurrected"":false,""created"":1,""changed"":1}"),
                "upgrade: row " & Target);
      end Put_Row;

      function Moved (Target : String; Want : Level) return Boolean is
        (Find (Up, Table, Target, Item) and then Item.Level = Want
         and then Ada.Strings.Fixed.Index
           (Stabbypossum_FS.Read_Text_File_Under
              (Up, Ada.Directories.Compose
                 (Table, GNAT.MD5.Digest (Target) & ".json")),
            """flag"":""" & Name (Want) & """") > 0);
   begin
      Check (Stabbypossum_FS.Create_Path_Under (Up, Table)
               and then Stabbypossum_FS.Write_Text_File_Under
                 (Up, Ada.Directories.Compose
                    (Ada.Directories.Compose (Up, "flags"), Flag_Id & ".json"),
                  "{""schema"":2,""id"":""" & Flag_Id & """,""name"":"
                  & """Spoilers"",""latency"":7200,""maximum"":2,"
                  & """period"":""hour"",""expiry"":3600,""created"":1}"),
             "upgrade: an added flag");
      Put_Row ("builtin.example", """reason"":""trolling"",""origin"":""hand""");
      Put_Row ("client.example", """reason"":""client mute"",""origin"":""client""");
      Put_Row ("added.example", """flag"":""" & Flag_Id & """,""origin"":""hand""");
      Put_Row ("numbers.example", """reason"":""Flood"",""origin"":""hand"","
               & """latency"":86400,""maximum"":3,""period"":""day""");
      Put_Row ("missing.example", """reason"":""Missing Host"","
               & """origin"":""protocol-check""");
      Put_Row ("damaged.example", """reason"":""no such reason"",""origin"":""hand""");
      Check (not Migrate (Up), "upgrade: moved, one row left");
      Check (Moved ("builtin.example", Slow), "upgrade: a reason of before");
      Check (Moved ("client.example", Slow), "upgrade: a client mute is Slow");
      Check (Moved ("added.example", Fast), "upgrade: an added flag");
      Check (Moved ("numbers.example", Chill), "upgrade: numbers of its own");
      Check (Moved ("missing.example", None)
               and then To_String (Item.Origin) = Origin_Missing_Host,
             "upgrade: Missing Host is None, known by its origin");
      Check (Find (Up, Table, "damaged.example", Item) and then Item.Level = None
               and then not Moved ("damaged.example", None),
             "upgrade: a row naming nothing known is read as None, left as it is");
      Check (Ada.Directories.Exists (Ada.Directories.Compose (Up, "flags")),
             "upgrade: the added flags stay while a row is not moved");
      Check (Remove (Up, Table, "damaged.example") and then Migrate (Up)
               and then not Ada.Directories.Exists
                 (Ada.Directories.Compose (Up, "flags")),
             "upgrade: every row moved, the added flags are gone");
      Check (Migrate (Up) and then Moved ("added.example", Fast),
             "upgrade: done again, nothing changes");
   end;

   --  The old per-user lists become rows, and their files go.
   declare
      Home   : constant String :=
        Ada.Directories.Compose (Ada.Directories.Compose (Base, "user"), "carol");
      Config : Stabbypossum_Server_Config.Server_Config;
      Old    : constant String := "https://example.org/users/old";
      Quiet  : constant String := "https://example.org/users/quiet";
      Table  : constant String := User_Table (Base, "carol");
   begin
      Config.Basedir := To_Unbounded_String (Base);
      Ada.Directories.Create_Path (Ada.Directories.Compose (Home, "muted"));
      Ada.Directories.Create_Path (Ada.Directories.Compose (Home, "limited"));
      Check (Stabbypossum_FS.Write_Text_File_Under
               (Base, Ada.Directories.Compose
                  (Ada.Directories.Compose (Home, "muted"), "a"),
                Old & ASCII.LF)
             and then Stabbypossum_FS.Write_Text_File_Under
               (Base, Ada.Directories.Compose
                  (Ada.Directories.Compose (Home, "limited"), "b"), Quiet),
             "old lists written");
      Stabbypossum_Remote_Policy_Convert.Run (Config);
      Check (Find (Base, Table, Old, Found) and then Found.Level = None,
             "a mute of before became None");
      Check (Find (Base, Table, Quiet, Found) and then Found.Level = Slow,
             "hiding boosts became Slow");
      Check (not Ada.Directories.Exists
               (Ada.Directories.Compose
                  (Ada.Directories.Compose (Home, "muted"), "a")),
             "the old file is gone");

      --  A standing block is not softened by a lighter row; a lighter
      --  row gives way to a block.
      Check (Put (Base, Table, Old, Chill, Origin_Hand, Instance => False)
               and then Find (Base, Table, Old, Found)
               and then Found.Level = None,
             "a block is not softened");
      Check (Put (Base, Table, Quiet, None, Origin_Automatic,
                  Instance => False)
               and then Find (Base, Table, Quiet, Found)
               and then Found.Level = None,
             "a block replaces a lighter row");
      Check (Resurrect (Base, Table, Quiet)
               and then Find (Base, Table, Quiet, Found)
               and then Found.Resurrected,
             "an automatic row is resurrected");
      Check (Resurrect (Base, Table, Old)
               and then Find (Base, Table, Old, Found)
               and then not Found.Resurrected,
             "a converted row is not resurrected by an event");
      Check (Put (Base, Table, "https://example.org/users/odd", Slow,
                  Origin_Protocol_Check, Instance => False)
               and then Resurrect (Base, Table, "https://example.org/users/odd")
               and then Find (Base, Table, "https://example.org/users/odd", Found)
               and then not Found.Resurrected,
             "a row of the protocol check is not resurrected by an event");
   end;

   --  The flags hold only what comes in: what we send is stopped by None
   --  alone, on the instance or by the author on the account, and any
   --  other row leaves it to go at once.
   declare
      Config  : Stabbypossum_Server_Config.Server_Config;
      Slowed  : constant String := "https://slow.example/users/a";
      Gone    : constant String := "https://gone.example/users/a";
      Muted   : constant String := "https://other.example/users/muted";
      Blocked : constant String := "https://other.example/users/blocked";
      Table   : constant String := User_Table (Base, "dave");
      function Rule (Actor : String) return Limit is
        (Stabbypossum_Remote_Policy_Gate.Outbound_Rule (Config, "dave", Actor));
   begin
      Config.Basedir := To_Unbounded_String (Base);
      Check (Put (Base, Instance_Table (Base), "slow.example", Slow,
                  Origin_Hand, Instance => True)
               and then Put (Base, Instance_Table (Base), "gone.example", None,
                             Origin_Hand, Instance => True)
               and then Put (Base, Table, Muted, Slow, Origin_Client,
                             Instance => False)
               and then Put (Base, Table, Blocked, None, Origin_Client,
                             Instance => False),
             "outbound: rows written");
      Check (Rule (Slowed) = No_Penalty, "outbound: Slow on the instance holds nothing");
      Check (Rule (Muted) = No_Penalty, "outbound: Slow on the account holds nothing");
      Check (Is_Block (Rule (Gone)), "outbound: None on the instance stops");
      Check (Is_Block (Rule (Blocked)), "outbound: None on the account stops");
      --  Kept five days in rate by an older release: it goes, it does
      --  not expire.
      declare
         Data   : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
         Now_Us : constant Long_Long_Integer := 1_800_000_000_000_000;
         Old_Us : constant Long_Long_Integer :=
           Now_Us - 5 * 86_400 * 1_000_000;
      begin
         Stabbypossum_JSON.Set_Field (Data, "target_actor", Slowed);
         Stabbypossum_JSON.Set_Field (Data, "inbox", "https://slow.example/inbox");
         Check (Stabbypossum_Remote_Policy_Gate.At_Rate
                  (Config, Stabbypossum_Spool_Envelope_Helpers.Output_Job,
                   Stabbypossum_Spool_Envelope_Helpers.Internal_Source,
                   "dave", "", Data, Old_Us, Now_Us).Action = Pass,
                "outbound: an old message of ours in rate goes, it does not expire");
         Stabbypossum_JSON.Set_Field (Data, "target_actor", Gone);
         Stabbypossum_JSON.Set_Field (Data, "inbox", "https://gone.example/inbox");
         Check (Stabbypossum_Remote_Policy_Gate.At_Rate
                  (Config, Stabbypossum_Spool_Envelope_Helpers.Output_Job,
                   Stabbypossum_Spool_Envelope_Helpers.Internal_Source,
                   "dave", "", Data, Old_Us, Now_Us).Action = Stop,
                "outbound: an old message of ours to a None instance stops");
      end;
   end;

   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("remote policy selftest ok");
   end if;
end Stabbypossum_Remote_Policy_Selftest;
