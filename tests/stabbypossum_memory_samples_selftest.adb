--  The Memory chart's samples: into the ring and onto the file, back
--  after a restart with the start mark where it was, what is older than
--  48 hours dropped, a damaged line and a line a crash cut short skipped
--  and gone from the file once it is read, the ring and the file bounded.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;

with Stabbypossum_Memory_Samples; use Stabbypossum_Memory_Samples;

procedure Stabbypossum_Memory_Samples_Selftest is
   use type Ada.Calendar.Time;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Root : constant String := Ada.Command_Line.Argument (1);
   File : constant String := Path (Root);
   Now  : constant Ada.Calendar.Time := Ada.Calendar.Clock;
   Then_S : constant Long_Long_Integer := Unix_Seconds (Now);

   function Content return String is
      use Ada.Streams.Stream_IO;
      F : File_Type;
   begin
      if not Ada.Directories.Exists (File) then
         return "";
      end if;
      Open (F, In_File, File);
      declare
         Text : String (1 .. Natural (Size (F)));
      begin
         String'Read (Stream (F), Text);
         Close (F);
         return Text;
      end;
   end Content;

   procedure Put_File (Text : String) is
      use Ada.Streams.Stream_IO;
      F : File_Type;
   begin
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (File));
      Create (F, Out_File, File);
      String'Write (Stream (F), Text);
      Close (F);
   end Put_File;

   function Lines (Text : String) return Natural is
      N : Natural := 0;
   begin
      for C of Text loop
         if C = ASCII.LF then
            N := N + 1;
         end if;
      end loop;
      return N;
   end Lines;

   function At_Age (Seconds : Long_Long_Integer; Started : Boolean := False)
      return Sample
   is (At_Time   => Then_S - Seconds,
       Heap      => 10_000_000 + Seconds,
       Resident  => 80_000_000 + Seconds,
       Anonymous => 60_000_000 + Seconds,
       Started   => Started);

   Bad : Natural;
begin
   --  A new basedir: nothing, and an empty file.
   declare
      W : Writer;
   begin
      Load (W, Root, Now);
      Check (Recent.Count = 0, "nothing at first");
      Check (Ada.Directories.Exists (File), "the file is made");
      for N in reverse 0 .. 9 loop
         Add (W, At_Age (Long_Long_Integer (N) * 300, Started => N = 9));
      end loop;
      Check (Recent.Count = 10, "ten in the ring");
      Check (Lines (Content) = 10, "ten lines on the file");
      Check (Recent.Items (1).Started and then not Recent.Items (2).Started,
             "the first is the start");
   end;

   --  A restart reads them back, start mark and values as they were,
   --  and goes on appending.
   declare
      W : Writer;
      Back : Snapshot;
   begin
      Load (W, Root, Now);
      Back := Recent;
      Check (Back.Count = 10, "ten back after a restart");
      Check (Back.Items (1) = At_Age (2_700, True), "the oldest as written");
      Check (Back.Items (10) = At_Age (0), "the newest as written");
      Add (W, At_Age (-60, Started => True));
      Check (Recent.Count = 11 and then Lines (Content) = 11,
             "the restart's sample appended");
      Check (Recent.Items (11).Started, "the restart is marked");
   end;

   --  Older than 48 hours dropped, a damaged line and a cut one skipped;
   --  the file read is written again without them.
   Put_File
     (Image (At_Age (49 * 3_600, True))
      & Image (At_Age (48 * 3_600 + 1))
      & "garbage" & ASCII.LF
      & "1" & ASCII.HT & "2" & ASCII.HT & "3" & ASCII.HT & "4" & ASCII.HT
      & "maybe" & ASCII.LF
      & Image (At_Age (47 * 3_600, True))
      & Image (At_Age (600))
      & Image (At_Age (300))
      & "1" & ASCII.HT & "2" & ASCII.HT & "3");
   declare
      W : Writer;
   begin
      Load (W, Root, Now);
      Check (Recent.Count = 3, "three kept of eight lines");
      Check (Recent.Items (1) = At_Age (47 * 3_600, True),
             "the oldest kept is the one under 48 hours");
      Check (Content = Image (At_Age (47 * 3_600, True))
               & Image (At_Age (600)) & Image (At_Age (300)),
             "the file is written again with what was kept");
      Add (W, At_Age (0));
      Check (Lines (Content) = 4
               and then Content (Content'Last) = ASCII.LF,
             "appended after the cut line, not onto it");
   end;
   declare
      Parsed : constant Snapshot :=
        Parse ("1" & ASCII.HT & "2" & ASCII.HT & "3" & ASCII.HT & "4"
               & ASCII.HT & "-" & ASCII.LF & "torn", Now, Bad);
   begin
      Check (Parsed.Count = 0 and then Bad = 1,
             "a line older than 48 h is not bad, a cut one is");
   end;

   --  Bounded: the ring keeps the newest Capacity, the file at most
   --  twice that many lines.
   declare
      W : Writer;
      Total : constant := 2 * Capacity + 7;
   begin
      Load (W, Root, Now);
      for N in reverse 1 .. Total loop
         Add (W, At_Age (Long_Long_Integer (N) * 60));
      end loop;
      Check (Recent.Count = Capacity, "the ring holds Capacity");
      Check (Recent.Items (Capacity) = At_Age (60), "the newest last");
      Check (Recent.Items (1) = At_Age (Long_Long_Integer (Capacity) * 60),
             "the oldest dropped first");
      Check (Lines (Content) <= 2 * Capacity, "the file stays bounded");
      declare
         Back : constant Snapshot := Parse (Content, Now, Bad);
      begin
         Check (Bad = 0 and then Back.Count = Capacity
                and then Back.Items (Capacity) = At_Age (60),
                "the file holds the ring's newest");
      end;
   end;

   --  The measure itself.
   declare
      Item : constant Sample := Measure (True, Now);
   begin
      Check (Item.At_Time = Then_S, "measured now");
      Check (Item.Resident > 0 and then Item.Anonymous > 0
             and then Item.Anonymous <= Item.Resident,
             "VmRSS and RssAnon read");
      Check (Item.Heap > 0, "heap in use read");
      Check (Item.Started, "start mark kept");
   end;

   --  A file that cannot be written is said, and the ring goes on.
   declare
      W : Writer;
      Blocked : constant String :=
        Ada.Directories.Compose (Root, "blocked");
   begin
      Ada.Directories.Create_Path (Blocked);
      --  "stats" a file: no stats/memory.txt can be made below it.
      declare
         use Ada.Streams.Stream_IO;
         F : File_Type;
      begin
         Create (F, Out_File, Ada.Directories.Compose (Blocked, "stats"));
         Close (F);
      end;
      Load (W, Blocked, Now);
      Add (W, At_Age (0, True));
      Check (Recent.Count = 1, "a sample kept in memory when the disk fails");
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("memory samples selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Memory_Samples_Selftest;
