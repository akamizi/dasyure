--  The remote policy table: the harsher rule wins number by number, a
--  row comes back as it was written, and its numbers come from the
--  reason unless somebody set them.

with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;

with Stabbypossum_Flag_Notice;
with Stabbypossum_FS;
with Stabbypossum_Policy_Flags;
with Stabbypossum_Policy_Reasons;
with Stabbypossum_Remote_Policy_Convert;
with Stabbypossum_Server_Config;
with Stabbypossum_Remote_Policy; use Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Rows; use Stabbypossum_Remote_Policy_Rows;

with Stabbypossum_Remote_Policy_Gate;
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
   Check (Both.Latency = 10 * Reasons.Day, "longer latency wins");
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
                 Reason => To_Unbounded_String ("trolling"),
                 Origin => To_Unbounded_String ("hand"),
                 others => <>)),
          "save");
   Check (Find (Base, Users, Actor, Found), "found");
   Check (Effective (Found, Instance => False) = Trolling,
          "numbers come from the reason");

   Found.Has_Values := True;
   Found.Values := (Latency => 7 * Reasons.Day, Maximum => 2, Per => Per_Day,
                    Expiry => 2 * Reasons.Hour);
   Check (Save (Base, Users, Found), "save by hand");
   Check (Find (Base, Users, Actor, Found)
            and then Effective (Found, Instance => False) = Found.Values
            and then Found.Values.Maximum = 2
            and then Found.Values.Expiry = 2 * Reasons.Hour,
          "numbers set by hand come back, the expiry with them");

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
                       = Reasons.Weights (Reasons.Antisocial),
          "an unreadable reason is a block");

   Found.Reason := To_Unbounded_String ("client mute");
   Check (Save (Base, Users, Found)
            and then Find (Base, Users, Actor, Found)
            and then Effective (Found, Instance => False)
                       = (Latency => 30 * Reasons.Day, Maximum => 0,
                          Per => Per_Day, Expiry => 0)
            and then To_String (Found.Reason)
                       = Reasons.Id (Reasons.Client_Mute),
          "a mute from a client app is 30 days and 0, read with its UUID");

   --  The expiry: stored with the row, a day by default, nothing when
   --  nothing passes; the shorter wins; rate stops what waited past it.
   Check (Default_Expiry (0) = 0
            and then Default_Expiry (5) = Default_Expiry_Seconds,
          "default expiry");
   Check (Harsher ((Latency => 0, Maximum => 5, Per => Per_Day,
                    Expiry => 3 * Reasons.Hour),
                   (Latency => 0, Maximum => 9, Per => Per_Day,
                    Expiry => 2 * Reasons.Day)).Expiry = 3 * Reasons.Hour,
          "the shorter expiry wins");
   Check (At_Rate ((Latency => Reasons.Hour, Maximum => 5, Per => Per_Day,
                    Expiry => Reasons.Hour),
                   In_Rate => Reasons.Hour, Over => True) = Stop
            and then At_Rate ((Latency => Reasons.Hour, Maximum => 5,
                               Per => Per_Day, Expiry => Reasons.Hour),
                              In_Rate => Reasons.Hour - 1,
                              Over => True) = Hold,
          "rate stops what waited in it past its expiry");

   --  The maximum first, the latency after: a payload under a maximum
   --  goes to rate as it arrives, latency or not; once counted it waits
   --  out its latency and then passes, and is not sent to rate again.
   declare
      Flagged : constant Limit :=
        (Latency => 14 * Reasons.Day, Maximum => 1, Per => Per_Week,
         Expiry => Reasons.Day);
   begin
      Check (At_Validation (Flagged, Social => False, Waited => 0,
                            Counted => False) = Queue_For_Rate,
             "under a maximum, to rate at once, before its latency");
      Check (At_Validation (Flagged, Social => False, Waited => Reasons.Day,
                            Counted => True) = Hold,
             "counted, its latency not over: held");
      Check (At_Validation (Flagged, Social => False,
                            Waited => 14 * Reasons.Day, Counted => True) = Pass,
             "counted, its latency over: passes, not to rate again");
      Check (At_Validation ((Flagged with delta Maximum => 0), Social => False,
                            Waited => 14 * Reasons.Day, Counted => True) = Stop,
             "counted, then blocked while it waited: stopped");
      Check (At_Validation ((Flagged with delta Maximum => Max_Count),
                            Social => False, Waited => 0,
                            Counted => False) = Hold,
             "no maximum: only the latency holds it");
      Check (At_Rate (Flagged, In_Rate => Reasons.Day - 1, Over => True) = Hold
               and then At_Rate (Flagged, In_Rate => Reasons.Day,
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
                        Reasons.Weights (Reasons.Client_Block));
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
        (Latency => 4 * Reasons.Day, Maximum => 7, Per => Per_Day,
         Expiry => Default_Expiry_Seconds);
      Block : constant Limit := Reasons.Weights (Reasons.Client_Block);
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

   --  A flag the administrator added: its numbers reach the row, read
   --  from the instance's folder or from the user's.
   declare
      package Flags renames Stabbypossum_Policy_Flags;
      Spoilers : constant Limit :=
        (Latency => 2 * Reasons.Day, Maximum => 4, Per => Per_Day,
         Expiry => Default_Expiry_Seconds);
      Home  : constant String :=
        Ada.Directories.Compose (Ada.Directories.Compose (Base, "user"), "bob");
      Uses_Count : Natural;
      Gone       : Flags.Flag;
      Spoiler_Id : constant String := Flags.New_Id;
   begin
      Check (Flags.Valid_Name ("Spoilers 2")
               and then Flags.Valid_Name ("no-dash (ok)")
               and then Flags.Valid_Name
                 (Character'Val (16#C2#) & Character'Val (16#A7#)
                  & " 130 StGB")
               and then Flags.Valid_Name ((1 .. 40 => 'x'))
               and then not Flags.Valid_Name ((1 .. 41 => 'x'))
               and then not Flags.Valid_Name ("")
               and then not Flags.Valid_Name (" Spoilers")
               and then not Flags.Valid_Name ("two  spaces")
               and then not Flags.Valid_Name ("a,b")
               and then not Flags.Valid_Name ("a""b")
               and then not Flags.Valid_Name ("tab" & ASCII.HT)
               and then not Flags.Valid_Name ("bad " & Character'Val (16#C3#)),
             "flag names");
      declare
         Sections : String (1 .. 80);
      begin
         for I in 1 .. 40 loop
            Sections (2 * I - 1 .. 2 * I) :=
              Character'Val (16#C2#) & Character'Val (16#A7#);
         end loop;
         Check (Flags.Valid_Name (Sections),
                "forty section signs are forty characters, not eighty");
      end;
      Check (Flags.Is_Builtin ("SPAM") and then Flags.Is_Builtin ("block")
               and then not Flags.Is_Builtin ("Spoilers"),
             "built-in names, old ones too, in any case");
      Check (Flags.Is_Id (Spoiler_Id)
               and then Flags.Save
               (Base, (Id => To_Unbounded_String (Spoiler_Id),
                       Name => To_Unbounded_String ("Spoilers"),
                       Values => Spoilers, Created => 1)),
             "flag saved");
      Found.Resurrected := False;
      Found.Has_Values := False;
      --  A row written before the UUIDs, by the name in any case.
      Found.Reason := To_Unbounded_String ("spoilers");
      Check (Save (Base, Users, Found)
               and then Find (Base, Users, Actor, Found)
               and then Found.Has_Flag
               and then To_String (Found.Reason) = Spoiler_Id
               and then Effective (Found, Instance => False) = Spoilers,
             "a row carries the UUID and the numbers of an added flag");
      Check (Flag_Name (Base, Spoiler_Id) = "Spoilers"
               and then Flags.Unique_Name (Base, "spoilers", "") = "spoilers-2"
               and then Flags.Unique_Name (Base, "Spoilers", Spoiler_Id)
                          = "Spoilers"
               and then Flags.Unique_Name (Base, "Spam", "") = "Spam-2",
             "names are read by UUID; one taken gets a suffix");
      Check (Flags.Save
               (Base, (Id => To_Unbounded_String (Spoiler_Id),
                       Name => To_Unbounded_String ("Plot Twists"),
                       Values => Spoilers, Created => 1))
               and then Find (Base, Users, Actor, Found)
               and then To_String (Found.Reason) = Spoiler_Id
               and then Flag_Name (Base, Spoiler_Id) = "Plot Twists",
             "a renamed flag reaches its rows without touching them");
      Check (Stabbypossum_FS.Write_Text_File_Under
               (Base, Ada.Directories.Compose (Home, "user.json"), "{}")
               and then Find (Home, Users, Actor, Found)
               and then Effective (Found, Instance => False) = Spoilers,
             "read from the user's folder too");
      Check (Uses (Base, Spoiler_Id, Uses_Count) and then Uses_Count = 1,
             "the rows that carry a flag are counted");
      Check (Flags.Remove (Base, Spoiler_Id)
               and then not Flags.Find_Id (Base, Spoiler_Id, Gone),
             "flag removed");
   end;

   Check (Remove (Base, Users, Actor)
            and then not Find (Base, Users, Actor, Found),
          "removed by hand");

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
      Check (Find (Base, Table, Old, Found)
               and then To_String (Found.Reason)
                          = Reasons.Id (Reasons.Antisocial)
               and then Is_Block (Found, Instance => False),
             "a mute became a block row");
      Check (Find (Base, Table, Quiet, Found)
               and then Effective (Found, Instance => False)
                          = (Latency => 15 * Reasons.Day, Maximum => 3,
                             Per => Per_Day,
                             Expiry => Default_Expiry_Seconds),
             "hiding boosts became 15 days and 3 a day");
      Check (not Ada.Directories.Exists
               (Ada.Directories.Compose
                  (Ada.Directories.Compose (Home, "muted"), "a")),
             "the old file is gone");

      --  A standing block is not softened by a lighter row; a lighter
      --  row gives way to a block.
      Check (Put (Base, Table, Old, "trolling", Origin_Hand, Instance => False)
               and then Find (Base, Table, Old, Found)
               and then To_String (Found.Reason)
                          = Reasons.Id (Reasons.Antisocial),
             "a block is not softened");
      Check (Put (Base, Table, Quiet, "block", Origin_Automatic,
                  Instance => False)
               and then Find (Base, Table, Quiet, Found)
               and then To_String (Found.Reason)
                          = Reasons.Id (Reasons.Antisocial),
             "a block replaces a lighter row");
      Check (Resurrect (Base, Table, Quiet)
               and then Find (Base, Table, Quiet, Found)
               and then Found.Resurrected,
             "an automatic row is resurrected");
      Check (Resurrect (Base, Table, Old)
               and then Find (Base, Table, Old, Found)
               and then not Found.Resurrected,
             "a converted row is not resurrected by an event");
   end;

   --  The upgrade: flags filed under their name's md5 and rows naming
   --  their flag, as production has them, moved to UUIDs at start; a
   --  move cut short (the new file written, the old not yet deleted) and
   --  done again gives the same flag, not a second one.
   declare
      Up      : constant String := Ada.Directories.Compose (Base, "upgrade");
      Folder  : constant String := Ada.Directories.Compose (Up, "flags");
      Old_File : constant String :=
        Ada.Directories.Compose (Folder, GNAT.MD5.Digest ("old flag") & ".json");
      Old_Text : constant String :=
        "{""schema"":1,""name"":""Old Flag"",""latency"":3600,"
        & """maximum"":2,""period"":""day"",""expiry"":60,""created"":1}";
      Host    : constant String := "upgrade.example";
      Actor   : constant String := "https://upgrade.example/users/u";
      Home    : constant String :=
        Ada.Directories.Compose (Ada.Directories.Compose (Up, "user"), "bob");
      Users   : constant String := Ada.Directories.Compose (Home, "policy");
      Mine    : constant Limit :=
        (Latency => 3600, Maximum => 2, Per => Per_Day, Expiry => 60);
      Item    : Row;
      Moved   : Stabbypossum_Policy_Flags.Flag;
      First_Id : Unbounded_String;
      Files   : Natural;

      function Row_Text (Table, Target : String) return String is
        (Stabbypossum_FS.Read_Text_File_Under
           (Up, Ada.Directories.Compose
                  (Table, GNAT.MD5.Digest (Target) & ".json")));

      function Count_Files return Natural is
         N : Natural := 0;
         procedure One (Path : String) is
            pragma Unreferenced (Path);
         begin
            N := N + 1;
         end One;
      begin
         if not Stabbypossum_FS.Scan_Immediate_Files_Under
           (Folder, One'Access)
         then
            return 0;
         end if;
         return N;
      end Count_Files;

      function Has (Text, Part : String) return Boolean is
        (Ada.Strings.Fixed.Index (Text, Part) > 0);
   begin
      Check (Stabbypossum_FS.Write_Text_File_Under (Up, Old_File, Old_Text)
               and then Stabbypossum_FS.Write_Text_File_Under
                 (Up, Ada.Directories.Compose (Home, "user.json"), "{}")
               and then Stabbypossum_FS.Create_Path_Under (Up, Users)
               and then Stabbypossum_FS.Create_Path_Under
                 (Up, Instance_Table (Up))
               and then Stabbypossum_FS.Write_Text_File_Under
                 (Up, Ada.Directories.Compose
                    (Instance_Table (Up), GNAT.MD5.Digest (Host) & ".json"),
                  "{""schema"":1,""target"":""" & Host & """,""reason"":"
                  & """old flag"",""origin"":""hand"",""resurrected"":false,"
                  & """created"":1,""changed"":1}")
               and then Stabbypossum_FS.Write_Text_File_Under
                 (Up, Ada.Directories.Compose
                    (Users, GNAT.MD5.Digest (Actor) & ".json"),
                  "{""schema"":1,""target"":""" & Actor & """,""reason"":"
                  & """client mute"",""origin"":""client"","
                  & """resurrected"":false,""created"":1,""changed"":1}"),
             "upgrade: the old layout written");
      Check (Find (Up, Instance_Table (Up), Host, Item)
               and then Effective (Item, Instance => False) = Mine,
             "upgrade: before the move a row by name has its flag's numbers");
      Check (Stabbypossum_Policy_Flags.Migrate (Up) and then Stabbypossum_Remote_Policy_Rows.Migrate (Up),
             "upgrade: moved");
      Check (Stabbypossum_Policy_Flags.Find (Up, "Old Flag", Moved)
               and then Stabbypossum_Policy_Flags.Is_Id (To_String (Moved.Id))
               and then To_String (Moved.Name) = "Old Flag"
               and then Moved.Values = Mine
               and then not Ada.Directories.Exists (Old_File)
               and then Count_Files = 1,
             "upgrade: one flag, its UUID, its name and numbers, the old file gone");
      First_Id := Moved.Id;
      Check (Has (Row_Text (Instance_Table (Up), Host),
                  """flag"":""" & To_String (First_Id) & """")
               and then not Has (Row_Text (Instance_Table (Up), Host), "reason")
               and then Has (Row_Text (Users, Actor),
                             """flag"":""" & Reasons.Id (Reasons.Client_Mute)
                             & """")
               and then Find (Up, Instance_Table (Up), Host, Item)
               and then Effective (Item, Instance => False) = Mine,
             "upgrade: the rows carry the UUIDs, the numbers unchanged");
      --  Cut short: the old file back beside the moved one.
      Check (Stabbypossum_FS.Write_Text_File_Under (Up, Old_File, Old_Text)
               and then Stabbypossum_Policy_Flags.Migrate (Up) and then Stabbypossum_Remote_Policy_Rows.Migrate (Up)
               and then Stabbypossum_Policy_Flags.Migrate (Up) and then Stabbypossum_Remote_Policy_Rows.Migrate (Up),
             "upgrade: done again, twice");
      Check (Stabbypossum_Policy_Flags.Find (Up, "Old Flag", Moved)
               and then Moved.Id = First_Id
               and then not Stabbypossum_Policy_Flags.Find (Up, "Old Flag-2", Moved)
               and then not Ada.Directories.Exists (Old_File)
               and then Count_Files = 1,
             "upgrade: a move done again gives the same flag, not a second");
      Check (Has (Row_Text (Instance_Table (Up), Host),
                  """flag"":""" & To_String (First_Id) & """"),
             "upgrade: the row still carries the same UUID");
   end;

   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("remote policy selftest ok");
   end if;
end Stabbypossum_Remote_Policy_Selftest;
