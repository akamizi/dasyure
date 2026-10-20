--  The sweeps that keep the two automatic instance lists honest read
--  them off disk, and the two lists are not written the same way: an
--  automatic block is a file holding a hostname, an opaque record is a
--  small JSON object that also carries what each probe answered.  One
--  reader serves both, which is exactly where a mistake would sit --
--  and a mistake here is silent, because an entry that cannot be read
--  is simply never re-checked and stays on the list for ever.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_FS;
with Stabbypossum_Instance_Auto_Block;
with Stabbypossum_Instance_Policy_Helpers;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Sweep_Schedule;

procedure Stabbypossum_Instance_Sweep_Selftest is
   use Ada.Strings.Unbounded;
   use type Ada.Directories.File_Kind;
   use type Stabbypossum_Instance_Auto_Block.Automatic_State;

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
begin
   pragma Assert (Root /= "");

   --  Nothing on disk at all: not an error, just nothing to do.
   Seen := 0;
   Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
     (Root, Stabbypossum_Instance_Auto_Block.Blocked_Automatically,
      25, Visited, Count'Access);
   pragma Assert (Visited = 0);
   pragma Assert (Seen = 0);

   --  An automatic block is the bare hostname.  The trailing newline is
   --  deliberate: a file written by a shell has one, and a hostname
   --  with a newline stuck to it probes nothing.
   Write (Auto_Dir, "aaa", "puntarella.party" & ASCII.LF);
   Write (Auto_Dir, "bbb", "example.test");

   Seen := 0;
   Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
     (Root, Stabbypossum_Instance_Auto_Block.Blocked_Automatically,
      25, Visited, Count'Access);
   pragma Assert (Visited = 2);
   pragma Assert (Seen = 2);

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

   --  An opaque record is JSON, and the host is one field of it.
   Write (Opaque_Dir, "ccc.json",
          "{""schema"":1,""host"":""quiet.test"","
          & """software"":""unknown"",""checked_at"":""2026-09-20""}");

   --  Unreadable entries must not stop the sweep: the rest of the list
   --  still deserves to be asked about.
   Write (Opaque_Dir, "ddd.json", "this is not json");
   Write (Opaque_Dir, "eee.json", "{""schema"":1}");

   Seen := 0;
   Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
     (Root, Stabbypossum_Instance_Auto_Block.Opaque_Instance,
      25, Visited, Count'Access);
   pragma Assert (Visited = 1);
   pragma Assert (Seen = 1);

   --  The two lists are separate populations and must not leak into
   --  each other: the daily sweep and the weekly one would otherwise
   --  treat the same host on the wrong clock.
   Seen := 0;
   Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
     (Root, Stabbypossum_Instance_Auto_Block.Blocked_Automatically,
      25, Visited, Count'Access);
   pragma Assert (Visited = 2);

   --  The other half of a sweep: what it hands each host on to.  The
   --  decision that follows is proved elsewhere and the probes
   --  themselves are unchanged, so what is left to show is that a host
   --  read off the list really does become a probe job in the spool --
   --  the join between the two, which no contract covers.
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

   --  Readmission itself.  The probes are unchanged and the decision is
   --  proved, but what the decision is worth depends on the removal
   --  actually happening -- to *both* readers of the list.  There is one
   --  list, `auto-block`, which the predicate asks about by path and the
   --  settings page lists by directory; they cannot disagree, and this
   --  is what says so.
   declare
      use Stabbypossum_Instance_Policy_Helpers;

      Host : constant String := "readmitted.test";

      --  Every probe answered, and answered clear: the peer is reachable
      --  and is neither blocking nor silencing us.  That, and only that,
      --  reopens the door.
      Clear : constant Probe_Report :=
        (Domain_Blocks  => Probe_Clear,
         Account_Lookup => Probe_Clear,
         Account_Search => Probe_Clear);

      --  Still shut out.
      Refused : constant Probe_Report :=
        (Domain_Blocks  => Probe_Suspended,
         Account_Lookup => Probe_Clear,
         Account_Search => Probe_Clear);

      Listed : Natural := 0;

      procedure Count_Listed (Found : String) is
      begin
         if Found = Host then
            Listed := Listed + 1;
         end if;
      end Count_Listed;

      --  What the settings page would show: the same directory it reads.
      function Shown return Natural is
         Reached : Natural := 0;
      begin
         Listed := 0;
         Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State
           (Root, Stabbypossum_Instance_Auto_Block.Blocked_Automatically,
            100, Reached, Count_Listed'Access);
         return Listed;
      end Shown;

      Applied : Integer;
   begin
      --  A peer that still refuses us is put on the list and stays there.
      Applied := Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Root, Host, "peer-stub", Refused);
      pragma Assert (Applied >= 0);
      pragma Assert
        (Stabbypossum_Instance_Auto_Block.Is_Automatically_Blocked (Root, Host));
      pragma Assert (Shown = 1);

      --  A second refusal changes nothing: the sweep runs every day and
      --  must not pile up entries for a peer already held.
      Applied := Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Root, Host, "peer-stub", Refused);
      pragma Assert (Applied >= 0);
      pragma Assert (Shown = 1);

      --  They stop.  Both readers must forget it, in the same breath.
      Applied := Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Root, Host, "peer-stub", Clear);
      pragma Assert (Applied >= 0);
      pragma Assert
        (not Stabbypossum_Instance_Auto_Block.Is_Automatically_Blocked
               (Root, Host));
      pragma Assert (Shown = 0);

      --  And readmission is not a one-way door: if they shut us out
      --  again, the next sweep puts them back.
      Applied := Stabbypossum_Instance_Auto_Block.Apply_Probe_Report
        (Root, Host, "peer-stub", Refused);
      pragma Assert (Applied >= 0);
      pragma Assert
        (Stabbypossum_Instance_Auto_Block.Is_Automatically_Blocked (Root, Host));
      pragma Assert (Shown = 1);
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

      --  The two schedules are separate: sweeping one must not put off
      --  the other, which runs on a week rather than a day.
      pragma Assert
        (Seconds_Since_Sweep (Root, Opaque_Instance) = Stabbypossum_Sweep_Schedule.Clock_Seconds'Last);

      Note_Sweep (Root, Opaque_Instance);
      pragma Assert (Seconds_Since_Sweep (Root, Opaque_Instance) < 60);
   end;

   Ada.Text_IO.Put_Line ("instance sweep selftest: PASS");
end Stabbypossum_Instance_Sweep_Selftest;
