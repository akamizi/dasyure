--  The probe and its sweep write and read only rows of the instance
--  table now.  What is checked here: the old automatic lists become
--  rows and are gone from disk, the sweep hands on the hosts of the
--  automatic rows and nothing else, a refused probe writes "probe
--  failed" and a clear one resurrects it, and a row written by hand is
--  never touched by either.

with Stabbypossum_Policy_Reasons;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_FS;
with Stabbypossum_Instance_Auto_Block;
with Stabbypossum_Instance_Policy_Helpers;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Remote_Policy_Convert;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Server_Config;
with Stabbypossum_Sweep_Schedule;

procedure Stabbypossum_Instance_Sweep_Selftest is
   use Ada.Strings.Unbounded;
   use type Ada.Directories.File_Kind;

   package Rows renames Stabbypossum_Remote_Policy_Rows;
   --  The spool nests by scope, state and bucket, and the shape is the
   --  spool's business rather than this test's: walk whatever is there.
   procedure Walk_Spool
     (Dir   : String;
      Visit : not null access procedure (Path : String))
   is
      Search : Ada.Directories.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
   begin
      if not Ada.Directories.Exists (Dir) then
         return;
      end if;

      Ada.Directories.Start_Search
        (Search, Dir, "",
         [Ada.Directories.Ordinary_File => True,
          Ada.Directories.Directory     => True,
          others                        => False]);

      while Ada.Directories.More_Entries (Search) loop
         Ada.Directories.Get_Next_Entry (Search, Item);

         declare
            Name : constant String := Ada.Directories.Simple_Name (Item);
            Path : constant String := Ada.Directories.Full_Name (Item);
         begin
            if Name /= "." and then Name /= ".." then
               if Ada.Directories.Kind (Item) = Ada.Directories.Directory then
                  Walk_Spool (Path, Visit);
               else
                  Visit (Path);
               end if;
            end if;
         end;
      end loop;

      Ada.Directories.End_Search (Search);
   end Walk_Spool;

   Root : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1)
      else "");

   Auto_Dir : constant String :=
     (if Root = "" then "/invalid"
      else Ada.Directories.Compose (Root, "auto-block"));
   Opaque_Dir : constant String :=
     (if Root = "" then "/invalid"
      else Ada.Directories.Compose (Root, "opaque-instance"));

   Seen : Natural := 0;

   procedure Count (Host : String) is
   begin
      --  An empty hostname must never be handed on: it would become a
      --  probe against nothing.
      pragma Assert (Host /= "");

      --  Nor a hostname with whitespace stuck to it.  A file written by
      --  anything but this program ends with a newline, and a probe
      --  against "example.test" & LF reaches nobody while looking in
      --  the log exactly like one that did.
      for Ch of Host loop
         pragma Assert (Ch > ' ');
      end loop;

      Seen := Seen + 1;
   end Count;

   procedure Write (Dir, Name, Content : String) is
      OK : Boolean;
   begin
      OK := Stabbypossum_FS.Create_Path_Under (Root, Dir);
      pragma Assert (OK);
      OK := Stabbypossum_FS.Write_Text_File_Under
        (Root, Ada.Directories.Compose (Dir, Name), Content);
      pragma Assert (OK);
   end Write;

   Visited : Natural := 0;
   Config  : Stabbypossum_Server_Config.Server_Config;
   Item    : Rows.Row;
begin
   pragma Assert (Root /= "");
   Config.Basedir := To_Unbounded_String (Root);

   --  Nothing on disk at all: not an error, just nothing to do.
   Seen := 0;
   Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
     (Root, Stabbypossum_Instance_Auto_Block.Blocked_Automatically,
      25, Visited, Count'Access);
   pragma Assert (Visited = 0);
   pragma Assert (Seen = 0);

   --  The old automatic lists, as they were written: a bare hostname,
   --  with and without a newline, and a JSON record.
   Write (Auto_Dir, "aaa", "puntarella.party" & ASCII.LF);
   Write (Auto_Dir, "bbb", "example.test");
   Write (Opaque_Dir, "ccc.json",
          "{""schema"":1,""host"":""quiet.test"","
          & """software"":""unknown"",""checked_at"":""2026-09-20""}");
   --  One that names nothing stays, for somebody to look at.
   Write (Opaque_Dir, "eee.json", "{""schema"":1}");
   Write (Ada.Directories.Compose (Root, "block"), "fff",
          "https://Handmade.Test/" & ASCII.LF);

   Stabbypossum_Remote_Policy_Convert.Run (Config);
   pragma Assert (not Stabbypossum_FS.Exists
                    (Ada.Directories.Compose (Auto_Dir, "aaa")));
   pragma Assert (not Stabbypossum_FS.Exists
                    (Ada.Directories.Compose (Opaque_Dir, "ccc.json")));
   pragma Assert (Stabbypossum_FS.Exists
                    (Ada.Directories.Compose (Opaque_Dir, "eee.json")));
   pragma Assert
     (Stabbypossum_Instance_Auto_Block.Is_Automatically_Blocked
        (Root, "puntarella.party"));
   pragma Assert
     (Stabbypossum_Instance_Auto_Block.Is_Manually_Blocked
        (Root, "handmade.test"));
   pragma Assert
     (Rows.Active (Root, Rows.Instance_Table (Root), "quiet.test", Item)
      and then To_String (Item.Reason)
                 = Stabbypossum_Policy_Reasons.Id
                     (Stabbypossum_Policy_Reasons.Unresponsive)
      and then not Item.Has_Values
      and then Rows.Effective (Item, Instance => True).Maximum = 10
      and then not Rows.Is_Block (Item, Instance => True));

   --  The sweep asks again about the rows the code wrote: the two
   --  automatic blocks and the probe row, not the one made by hand.
   Seen := 0;
   Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
     (Root, Stabbypossum_Instance_Auto_Block.Blocked_Automatically,
      25, Visited, Count'Access);
   pragma Assert (Visited = 3);
   pragma Assert (Seen = 3);

   --  The limit is what keeps a long list from becoming one burst of
   --  requests at somebody else's server.
   Seen := 0;
   Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
     (Root, Stabbypossum_Instance_Auto_Block.Blocked_Automatically,
      1, Visited, Count'Access);
   pragma Assert (Visited = 1);
   pragma Assert (Seen = 1);

   --  A limit of zero asks for nothing and must do nothing.
   Seen := 0;
   Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
     (Root, Stabbypossum_Instance_Auto_Block.Blocked_Automatically,
      0, Visited, Count'Access);
   pragma Assert (Visited = 0);
   pragma Assert (Seen = 0);

   --  The other half of a sweep: what it hands each host on to.  What
   --  is left to show is that a host read off the table really does
   --  become a probe job in the spool -- the join between the two,
   --  which no contract covers.
   declare
      Published : constant Boolean :=
        Stabbypossum_Queue_Publisher.Publish_Instance_Policy_Probe
          (Root, "puntarella.party");
      Found : Boolean := False;

      procedure Look (Path : String) is
         Text    : Unbounded_String;
         Read_OK : Boolean := False;
      begin
         Stabbypossum_FS.Read_Exact_File_Under (Root, Path, Text, Read_OK);
         if Read_OK
           and then Ada.Strings.Fixed.Index
                      (To_String (Text), "instance_policy_probe") > 0
           and then Ada.Strings.Fixed.Index
                      (To_String (Text), "puntarella.party") > 0
         then
            Found := True;
         end if;
      end Look;
   begin
      pragma Assert (Published);

      Walk_Spool (Ada.Directories.Compose (Root, "spool"), Look'Access);
      pragma Assert (Found);
   end;

   --  What the probe writes.
   declare
      use Stabbypossum_Instance_Policy_Helpers;

      Host : constant String := "readmitted.test";

      Clear : constant Probe_Report :=
        (Domain_Blocks  => Probe_Clear,
         Account_Lookup => Probe_Clear,
         Account_Search => Probe_Clear);

      Refused : constant Probe_Report :=
        (Domain_Blocks  => Probe_Suspended,
         Account_Lookup => Probe_Clear,
         Account_Search => Probe_Clear);

      function Held return Boolean is
         Found : Rows.Row;
      begin
         return Rows.Active (Root, Rows.Instance_Table (Root), Host, Found)
           and then To_String (Found.Reason)
                      = Stabbypossum_Policy_Reasons.Id
                          (Stabbypossum_Policy_Reasons.Unresponsive);
      end Held;

      Applied : Integer;
   begin
      --  A peer that refuses us gets its row: seven days, ten a day.
      Applied := Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Root, Host, "peer-stub", Refused);
      pragma Assert (Applied >= 0);
      pragma Assert (Held);

      --  A clear probe resurrects it; the row stays in the table.
      Applied := Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Root, Host, "peer-stub", Clear);
      pragma Assert (Applied >= 0);
      pragma Assert (not Held);
      pragma Assert
        (Rows.Find (Root, Rows.Instance_Table (Root), Host, Item)
         and then Item.Resurrected);

      --  And shut out again, the row stands again.
      Applied := Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Root, Host, "peer-stub", Refused);
      pragma Assert (Applied >= 0);
      pragma Assert (Held);

      --  A row made by hand is the administrator's: neither a clear
      --  probe nor a refused one changes it.
      Applied := Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Root, "handmade.test", "peer-stub", Clear);
      pragma Assert (Applied >= 0);
      pragma Assert
        (Stabbypossum_Instance_Auto_Block.Is_Manually_Blocked
           (Root, "handmade.test"));
   end;

   --  The schedule, which is kept on disk so that a restart does not
   --  reset it.  Its failure mode is not "late" but "every cycle": a
   --  mark that never lands means the sweep is always due, and each one
   --  knocks three times on somebody else's server.
   declare
      use Stabbypossum_Instance_Auto_Block;
   begin
      --  Nothing has ever swept, so a sweep is due at once.
      pragma Assert
        (Seconds_Since_Sweep (Root, Blocked_Automatically) = Stabbypossum_Sweep_Schedule.Clock_Seconds'Last);
      pragma Assert
        (Stabbypossum_Sweep_Schedule.Is_Due
           (Seconds_Since_Sweep (Root, Blocked_Automatically),
            Stabbypossum_Sweep_Schedule.Daily));

      Note_Sweep (Root, Blocked_Automatically);

      --  And now it is not, until a day has gone by.
      pragma Assert
        (Seconds_Since_Sweep (Root, Blocked_Automatically) < 60);
      pragma Assert
        (not Stabbypossum_Sweep_Schedule.Is_Due
               (Seconds_Since_Sweep (Root, Blocked_Automatically),
                Stabbypossum_Sweep_Schedule.Daily));

   end;

   Ada.Text_IO.Put_Line ("instance sweep selftest: PASS");
end Stabbypossum_Instance_Sweep_Selftest;
