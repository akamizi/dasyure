--  The Stats page's counts: by the hour, to disk and back, a retry to
--  the same inbox is a duplicate and the same activity to another inbox
--  is not, a week is kept and no more; the lights turn where the page
--  says they do; and the live heap the smoke's leak rounds read from
--  the page follows what is held, the ring of ids it holds stopping at
--  its 5,000; and the Memory chart draws what its samples hold.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with Ada.Unchecked_Deallocation;

with Stabbypossum_Host_Resources;
with Stabbypossum_Memory_Samples;
with Stabbypossum_Stats; use Stabbypossum_Stats;
with Stabbypossum_Stats_Report; use Stabbypossum_Stats_Report;

procedure Stabbypossum_Stats_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Count (Map : Count_Maps.Map; Key : String) return Natural is
     (if Map.Contains (Key) then Map.Element (Key) else 0);

   Root  : constant String := Ada.Command_Line.Argument (1);
   Stamp : constant String := Hour_Stamp (Ada.Calendar.Clock);
   Key   : constant String :=
     Event_Key ("warn", "queue.output", "delivery-failed", "timeout");
   Old_Day : constant String :=
     Ada.Directories.Compose
       (Ada.Directories.Compose (Root, "stats"), "20000101");
   Now_Hour : Hour_Counts;
begin
   Count_Event ("info", "x", "y", "z");   --  before Configure: nothing
   Configure (Root);
   Count_Event ("warn", "queue.output", "delivery-failed", "timeout");
   Count_Event ("warn", "queue.output", "delivery-failed", "timeout");
   Count_Inbound ("akkoma.example", "https://akkoma.example/a/1", "/uriel/inbox");
   Count_Inbound ("akkoma.example", "https://akkoma.example/a/1", "/uriel/inbox");
   Count_Inbound ("akkoma.example", "https://akkoma.example/a/1", "/loweel/inbox");
   Count_Host (Outbound_Failed, "dead.example");

   Now_Hour := Read_Hour (Stamp);
   Check (Count (Now_Hour.Events, Key) = 2, "events counted");
   Check (Count (Now_Hour.Events, Event_Key ("info", "x", "y", "z")) = 0,
          "nothing counted before Configure");
   Check (Count (Now_Hour.Hosts (Inbound), "akkoma.example") = 3,
          "inbound counted");
   Check (Count (Now_Hour.Hosts (Duplicate), "akkoma.example") = 1,
          "a retry to the same inbox is one duplicate, another inbox none");
   Check (Count (Now_Hour.Hosts (Outbound_Failed), "dead.example") = 1,
          "outbound failure counted");

   Ada.Directories.Create_Path (Old_Day);
   Check (Flush, "flush");
   Check (Ada.Directories.Exists (Hour_Path (Root, Stamp)), "hour on disk");
   Check (not Ada.Directories.Exists (Old_Day), "older than a week removed");

   declare
      Back : constant Hour_Counts :=
        Parse (Image (Now_Hour) & "garbage line" & ASCII.LF
               & "E" & ASCII.HT & "k" & ASCII.HT & "x" & ASCII.LF);
   begin
      Check (Count (Back.Events, Key) = 2, "events survive the file");
      Check (Count (Back.Hosts (Duplicate), "akkoma.example") = 1,
             "hosts survive the file");
      Check (not Back.Events.Contains ("k"), "a damaged line is skipped");
   end;

   --  A restart reads the hour back and goes on.
   Configure (Root);
   Count_Event ("warn", "queue.output", "delivery-failed", "timeout");
   Check (Count (Read_Hour (Stamp).Events, Key) = 3, "restart goes on");

   Check (Inbound_Light (10, 0.0) = Unknown, "no history: unknown");
   Check (Inbound_Light (60, 100.0) = Green, "60% inbound: green");
   Check (Inbound_Light (40, 100.0) = Yellow, "40% inbound: yellow");
   Check (Inbound_Light (10, 100.0) = Red, "10% inbound: red");
   Check (Errors_Light (0) = Green and then Errors_Light (1) = Yellow
          and then Errors_Light (11) = Red, "error light");
   Check (Waiting_Light (60.0) = Green and then Waiting_Light (300.0) = Yellow
          and then Waiting_Light (700.0) = Red, "waiting light");
   Check (Outbound_Light (0, 0, 0) = Unknown
          and then Outbound_Light (80, 20, 5) = Green
          and then Outbound_Light (60, 40, 5) = Yellow
          and then Outbound_Light (30, 70, 5) = Red, "outbound light");
   Check (Outbound_Light (30, 70, 0) = Red,
          "outbound: failures with no host named are not excused");
   Check (Outbound_Light (1, 11, 1) = Yellow,
          "outbound: every failure to one host is yellow, not red");
   Check (Duplicates_Light (100, 10) = Green
          and then Duplicates_Light (100, 30) = Yellow, "duplicates light");
   Check (Disk_Light (50.0) = Green and then Disk_Light (15.0) = Yellow
          and then Disk_Light (5.0) = Red, "disk light");
   Check (Stale_Light (0) = Green and then Stale_Light (1) = Yellow,
          "stale light");

   --  The page's heap row is the newest sample, not a fresh reading.
   declare
      Samples : Stabbypossum_Memory_Samples.Snapshot;
   begin
      Check (Ada.Strings.Fixed.Index
               (Stabbypossum_Stats_Report.Heap_Row_Of (Samples), "unknown") > 0,
             "no sample: the heap row says unknown");
      Samples.Count := 2;
      Samples.Items (1).Heap := 1_048_576;
      Samples.Items (2).Heap := 5_242_880;
      Check (Ada.Strings.Fixed.Index
               (Stabbypossum_Stats_Report.Heap_Row_Of (Samples),
                "data-bytes=""5242880""") > 0,
             "the heap row is the newest sample's");
   end;

   --  The heap in use counts a block while it is held and not after.
   declare
      type Block_Access is access String;
      procedure Free is new Ada.Unchecked_Deallocation (String, Block_Access);
      Before : constant Long_Long_Integer :=
        Stabbypossum_Host_Resources.Heap_In_Use;
      Block  : Block_Access := new String'(1 .. 1_048_576 => 'x');
      Held   : constant Long_Long_Integer :=
        Stabbypossum_Host_Resources.Heap_In_Use;
   begin
      Check (Before > 0, "the heap in use is known");
      Check (Held - Before >= 1_048_576,
             "a block held is in the heap in use");
      Free (Block);
      Check (Stabbypossum_Host_Resources.Heap_In_Use - Before < 65_536,
             "a block given back is not");
   end;

   --  Duplicates are told from the last 5,000 ids: past them the ring
   --  takes no more memory, however many arrive (the leak rounds' plateau).
   declare
      function Id (N : Positive) return String is
        ("https://akkoma.example/a/"
         & Ada.Strings.Fixed.Trim (Integer'Image (100_000 + N),
                                   Ada.Strings.Left));
      Full : Long_Long_Integer;
   begin
      for N in 1 .. 5_000 loop
         Count_Inbound ("akkoma.example", Id (N), "/uriel/inbox");
      end loop;
      Full := Stabbypossum_Host_Resources.Heap_In_Use;
      for N in 5_001 .. 10_000 loop
         Count_Inbound ("akkoma.example", Id (N), "/uriel/inbox");
      end loop;
      Check (Stabbypossum_Host_Resources.Heap_In_Use - Full < 65_536,
             "5,000 more ids leave the ring's memory as it was");
   end;

   --  The Memory chart: a line per series, broken at a restart and
   --  where samples are missing, a start drawn, a lone sample a dot,
   --  what is before its 48 hours left out.
   declare
      package MS renames Stabbypossum_Memory_Samples;
      Now     : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Seconds : constant Long_Long_Integer := MS.Unix_Seconds (Now);
      Samples : MS.Snapshot;

      procedure Put (Age : Long_Long_Integer; Started : Boolean := False) is
      begin
         Samples.Count := Samples.Count + 1;
         Samples.Items (Samples.Count) :=
           (At_Time => Seconds - Age, Heap => 20 * 2 ** 20,
            Resident => 100 * 2 ** 20, Anonymous => 70 * 2 ** 20,
            Started => Started);
      end Put;

      function Has (Text, Part : String) return Boolean is
        (Ada.Strings.Fixed.Index (Text, Part) > 0);

      function Times (Text, Part : String) return Natural is
        (Ada.Strings.Fixed.Count (Text, Part));

      Empty : constant String := Memory_Chart (Samples, Now);
   begin
      Check (Has (Empty, ">Memory") and then Has (Empty, "no sample yet")
             and then Has (Empty, "data-samples=""0"""),
             "the Memory chart with no sample");
      Put (50 * 3_600, Started => True);         --  before the chart
      Put (3_000, Started => True);
      Put (2_700);
      Put (2_400);
      Put (600);                                 --  after a gap: a dot
      Put (0, Started => True);                  --  restarted
      Put (-0);
      Samples.Items (Samples.Count).Heap := -1;  --  heap unknown
      declare
         Page : constant String := Memory_Chart (Samples, Now);
      begin
         Check (Has (Page, "data-samples=""6"""), "six samples drawn");
         Check (Has (Page, "data-starts=""2"""), "two starts marked");
         Check (Has (Page, "peak 100 MiB"), "the peak in MiB");
         Check (Has (Page, "50 MiB</text>"), "half the peak on the axis");
         --  Each series: 3,000-2,400 a line; 600 a dot; then the restart
         --  begins another line (two samples for VmRSS and RssAnon, one
         --  for the heap, its last one unknown).
         Check (Times (Page, "<polyline") = 2 + 2 + 1,
                "lines broken at the gap and the restart");
         Check (Times (Page, "<circle") = 1 + 1 + 2, "lone samples dotted");
         Check (Has (Page, "VmRSS 100 MiB, RssAnon 70 MiB, heap in use "
                     & "20 MiB"), "an hour's values on hover");
      end;
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("stats selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Stats_Selftest;
