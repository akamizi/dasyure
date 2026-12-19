with Ada.Environment_Variables;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Dasyure_Host_Resources;
with Dasyure_Log;
with Dasyure_Markdown_Render;
with Dasyure_Remote_Policy_Rows;
with Dasyure_Spool_Gauges;
with Dasyure_Spool_IO.V2;
with Dasyure_Spool_Journal;
with Dasyure_Spool_Queues;
with Dasyure_Spool_Watchdog;
with Dasyure_Stats;
with Dasyure_Version;

package body Dasyure_Stats_Report is
   use type Ada.Calendar.Time;
   use Dasyure_Stats;

   Chart_Hours : constant := 48;

   --  Spool states a job only passes through: one that sits in them is
   --  a queue that stopped.  The door out is eight lanes, egress-0 ..
   --  egress-7, and each is one of them.
   Waiting_States : constant array (1 .. 4) of access constant String :=
     [new String'("ingress"), new String'("validation"),
      new String'("ready"), new String'("local")];

   Inbound_Accepted : constant String := "info|activitypub.inbound|accepted|";
   Inbound_Rejected : constant String := "|activitypub.inbound|reject|";
   Out_Delivered    : constant String := "info|queue.output|delivered|";
   Out_Failed       : constant String := "|queue.output|delivery-failed|";

   function Esc (Text : String) return String
     renames Dasyure_Markdown_Render.HTML_Escape;

   function Big (N : Long_Long_Integer) return String is
     (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (N), Ada.Strings.Left));

   function Num (N : Natural) return String is (Big (Long_Long_Integer (N)));

   function Percent (Part, Whole : Natural) return Float is
     (if Whole = 0 then 0.0 else 100.0 * Float (Part) / Float (Whole));

   function Pct (Value : Float) return String is
     (Num (Natural (Float'Max (0.0, Float'Rounding (Value)))) & "%");

   function Age (Seconds : Duration) return String is
      S : constant Long_Long_Integer :=
        Long_Long_Integer (Duration'Max (0.0, Seconds));
   begin
      if S < 120 then
         return Big (S) & " s";
      elsif S < 7_200 then
         return Big (S / 60) & " min";
      elsif S < 172_800 then
         return Big (S / 3_600) & " h";
      else
         return Big (S / 86_400) & " d";
      end if;
   end Age;

   function Bytes (N : Long_Long_Integer) return String is
     (if N >= 2 ** 30 then Big (N / 2 ** 20 / 1024) & "."
        & Big ((N / 2 ** 20 mod 1024) * 10 / 1024) & " GiB"
      else Big (N / 2 ** 20) & " MiB");

   --  The heap in use is the newest memory sample, taken by the stats
   --  flusher every five minutes: reading it again here would take
   --  glibc's arena locks on every page load (mallinfo2 walks the free
   --  chunks under them) and could hold up allocations everywhere.  The
   --  smoke's leak rounds need it exact at the moment they ask, so a test
   --  run sets DASYURE_FRESH_HEAP=1 and the row reads it then.  The
   --  exact count rides in data-bytes, for the smoke's leak bound.
   Fresh_Heap : constant Boolean :=
     Ada.Environment_Variables.Exists ("DASYURE_FRESH_HEAP")
     and then Ada.Environment_Variables.Value ("DASYURE_FRESH_HEAP") = "1";

   function Heap_Row_Of
     (Samples : Dasyure_Memory_Samples.Snapshot) return String
   is
      Held : constant Long_Long_Integer :=
        (if Samples.Count = 0 then -1
         else Samples.Items (Samples.Count).Heap);
   begin
      return "<tr><td>heap in use</td><td class=""right aligned"""
        & (if Held < 0 then ">unknown"
           else " data-bytes=""" & Big (Held) & """>" & Bytes (Held))
        & "</td></tr>";
   end Heap_Row_Of;

   function Heap_Row return String is
   begin
      if Fresh_Heap then
         declare
            Now : Dasyure_Memory_Samples.Snapshot;
         begin
            Now.Count := 1;
            Now.Items (1).Heap := Dasyure_Host_Resources.Heap_In_Use;
            return Heap_Row_Of (Now);
         end;
      end if;
      return Heap_Row_Of (Dasyure_Memory_Samples.Recent);
   end Heap_Row;

   --  Lights ---------------------------------------------------------------

   function Inbound_Light (Last_Hour : Natural; Average : Float) return Light is
     (if Average < 1.0 then Unknown
      elsif Float (Last_Hour) < 0.2 * Average then Red
      elsif Float (Last_Hour) < 0.5 * Average then Yellow
      else Green);

   function Errors_Light (This_Hour : Natural) return Light is
     (if This_Hour > 10 then Red elsif This_Hour >= 1 then Yellow else Green);

   function Waiting_Light (Oldest_Seconds : Duration) return Light is
     (if Oldest_Seconds > 600.0 then Red
      elsif Oldest_Seconds > 120.0 then Yellow
      else Green);

   --  Failures that all went to one host are that host's trouble, not
   --  ours (none named: no telling, so not excused): at most yellow (a
   --  night hour of 12 deliveries, 11 to one slow server, showed red).
   function Outbound_Light
     (Delivered, Failed : Natural; Failing_Hosts : Natural) return Light
   is
     (if Delivered + Failed = 0 then Unknown
      elsif Percent (Failed, Delivered + Failed) > 60.0
        and then Failing_Hosts /= 1
      then Red
      elsif Percent (Failed, Delivered + Failed) > 30.0 then Yellow
      else Green);

   function Duplicates_Light (Inbound, Duplicates : Natural) return Light is
     (if Inbound = 0 then Unknown
      elsif Percent (Duplicates, Inbound) > 20.0 then Yellow
      else Green);

   function Disk_Light (Free_Percent : Float) return Light is
     (if Free_Percent < 10.0 then Red
      elsif Free_Percent < 20.0 then Yellow
      else Green);

   function Stale_Light (Stale_Users : Natural) return Light is
     (if Stale_Users > 0 then Yellow else Green);

   Light_Color : constant array (Light) of access constant String :=
     [Green  => new String'("var(--xeno-chart-green)"),
      Yellow => new String'("var(--xeno-chart-yellow)"),
      Red    => new String'("var(--xeno-chart-red)"),
      Unknown => new String'("var(--xeno-chart-grey)")];

   function Tile (Label, Value, Detail : String; State : Light) return String is
     ("<div class=""ui segment"" style=""margin:0;border-left:8px solid "
      & Light_Color (State).all & """>"
      & "<div style=""font-size:.85em;opacity:.75"">" & Esc (Label) & "</div>"
      & "<div style=""font-size:1.6em;font-weight:bold"">" & Esc (Value)
      & "</div>"
      & "<div style=""font-size:.8em;opacity:.7"">" & Esc (Detail) & "</div>"
      & "</div>");

   --  Counting -------------------------------------------------------------

   function Sum (Counts : Hour_Counts; Pattern : String) return Natural is
      Total : Natural := 0;
   begin
      for Position in Counts.Events.Iterate loop
         declare
            Key : constant String := Count_Maps.Key (Position);
         begin
            if (Pattern (Pattern'First) = '|'
                and then Ada.Strings.Fixed.Index (Key, Pattern) > 0)
              or else (Key'Length >= Pattern'Length
                       and then Key (Key'First .. Key'First + Pattern'Length - 1)
                         = Pattern)
            then
               Total := Total + Count_Maps.Element (Position);
            end if;
         end;
      end loop;
      return Total;
   end Sum;

   function Total (Map : Count_Maps.Map) return Natural is
      Result : Natural := 0;
   begin
      for N of Map loop
         Result := Result + N;
      end loop;
      return Result;
   end Total;

   procedure Merge (Into : in out Count_Maps.Map; From : Count_Maps.Map) is
   begin
      for Position in From.Iterate loop
         declare
            Key : constant String := Count_Maps.Key (Position);
         begin
            if Into.Contains (Key) then
               Into.Replace
                 (Key, Into.Element (Key) + Count_Maps.Element (Position));
            else
               Into.Insert (Key, Count_Maps.Element (Position));
            end if;
         end;
      end loop;
   end Merge;

   type Pair is record
      Key   : Unbounded_String;
      Count : Natural;
   end record;

   function Before (Left, Right : Pair) return Boolean is
     (Left.Count > Right.Count
      or else (Left.Count = Right.Count and then Left.Key < Right.Key));

   package Pair_Vectors is new Ada.Containers.Vectors (Positive, Pair);
   package Pair_Sorting is new Pair_Vectors.Generic_Sorting (Before);

   function Sorted (Map : Count_Maps.Map) return Pair_Vectors.Vector is
      Result : Pair_Vectors.Vector;
   begin
      for Position in Map.Iterate loop
         Result.Append
           (Pair'(To_Unbounded_String (Count_Maps.Key (Position)),
                  Count_Maps.Element (Position)));
      end loop;
      Pair_Sorting.Sort (Result);
      return Result;
   end Sorted;

   --  Files ----------------------------------------------------------------

   --  The instance's rows that mark a host missing.
   function Missing_Hosts (Base : String) return Natural is
      package Rows renames Dasyure_Remote_Policy_Rows;
      Count : Natural := 0;
      procedure Visit (Item : Rows.Row) is
      begin
         if To_String (Item.Origin) = Rows.Origin_Missing_Host
           and then not Item.Resurrected
         then
            Count := Count + 1;
         end if;
      end Visit;
   begin
      if Rows.Scan (Base, Rows.Instance_Table (Base), Visit'Access) then
         null;
      end if;
      return Count;
   end Missing_Hosts;

   function Count_Files
     (Dir    : String;
      Oldest : in out Ada.Calendar.Time;
      Track  : Boolean) return Natural
   is
      Search : Ada.Directories.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
      Result : Natural := 0;
      use Ada.Directories;
   begin
      if not Exists (Dir) or else Kind (Dir) /= Directory then
         return 0;
      end if;
      Start_Search (Search, Dir, "");
      while More_Entries (Search) loop
         Get_Next_Entry (Search, Item);
         declare
            Name : constant String := Simple_Name (Item);
         begin
            if Name /= "." and then Name /= ".." then
               if Kind (Item) = Directory then
                  Result := Result + Count_Files (Full_Name (Item), Oldest, Track);
               elsif Kind (Item) = Ordinary_File then
                  Result := Result + 1;
                  if Track and then Modification_Time (Item) < Oldest then
                     Oldest := Modification_Time (Item);
                  end if;
               end if;
            end if;
         end;
      end loop;
      End_Search (Search);
      return Result;
   exception
      when others =>
         return Result;
   end Count_Files;

   --  Entries of a folder that are not the cached copy "<md5>_a.json".
   function Count_Records (Dir : String) return Natural is
      Search : Ada.Directories.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
      Result : Natural := 0;
      use Ada.Directories;
   begin
      if not Exists (Dir) then
         return 0;
      end if;
      Start_Search (Search, Dir, "*.json", [Ordinary_File => True, others => False]);
      while More_Entries (Search) loop
         Get_Next_Entry (Search, Item);
         declare
            Name : constant String := Simple_Name (Item);
         begin
            if Name'Length < 7
              or else Name (Name'Last - 6 .. Name'Last) /= "_a.json"
            then
               Result := Result + 1;
            end if;
         end;
      end loop;
      End_Search (Search);
      return Result;
   exception
      when others =>
         return Result;
   end Count_Records;

   function Subdirectories (Dir : String) return Pair_Vectors.Vector is
      Search : Ada.Directories.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
      Result : Pair_Vectors.Vector;
      use Ada.Directories;
   begin
      if not Exists (Dir) then
         return Result;
      end if;
      Start_Search (Search, Dir, "", [Directory => True, others => False]);
      while More_Entries (Search) loop
         Get_Next_Entry (Search, Item);
         if Simple_Name (Item) /= "." and then Simple_Name (Item) /= ".." then
            Result.Append (Pair'(To_Unbounded_String (Simple_Name (Item)), 0));
         end if;
      end loop;
      End_Search (Search);
      return Result;
   exception
      when others =>
         return Result;
   end Subdirectories;

   --  Chart ----------------------------------------------------------------

   type Row is array (1 .. Chart_Hours) of Natural;
   type Rows is array (Positive range <>) of Row;
   type Names is array (Positive range <>) of access constant String;

   --  Built once, as the arrays above: a `new` inside the call would
   --  allocate a fresh copy at every render and never free it.
   Inbound_Labels : constant Names :=
     [new String'("accepted"), new String'("rejected")];
   Inbound_Colors : constant Names :=
     [new String'("var(--xeno-chart-blue)"),
      new String'("var(--xeno-chart-red)")];
   Outbound_Labels : constant Names :=
     [new String'("delivered"), new String'("failed")];
   Outbound_Colors : constant Names :=
     [new String'("var(--xeno-chart-green)"),
      new String'("var(--xeno-chart-red)")];
   Problem_Labels : constant Names :=
     [new String'("errors"), new String'("warnings")];
   Problem_Colors : constant Names :=
     [new String'("var(--xeno-chart-red)"),
      new String'("var(--xeno-chart-orange)")];

   --  Stacked bars, one per hour, oldest on the left; the hour of day
   --  under every sixth.
   function Chart
     (Title  : String;
      Labels : Names;
      Colors : Names;
      Series : Rows;
      Hours  : Pair_Vectors.Vector) return String
   is
      Width  : constant := 10;
      Height : constant := 110;
      Peak   : Natural := 1;
      Result : Unbounded_String;
   begin
      for H in Row'Range loop
         declare
            Stack : Natural := 0;
         begin
            for S of Series loop
               Stack := Stack + S (H);
            end loop;
            Peak := Natural'Max (Peak, Stack);
         end;
      end loop;
      Append
        (Result,
         "<h4 class=""ui header"">" & Esc (Title)
         & " <span style=""font-weight:normal;font-size:.8em;opacity:.7"">"
         & "peak " & Num (Peak) & "/h</span></h4>"
         & "<svg viewBox=""0 0 " & Num (Chart_Hours * Width) & " "
         & Num (Height + 14) & """ style=""width:100%;max-width:720px;"
         & "height:auto"" role=""img"" aria-label=""" & Esc (Title) & """>"
         & "<line x1=""0"" y1=""" & Num (Height) & """ x2="""
         & Num (Chart_Hours * Width) & """ y2=""" & Num (Height)
         & """ style=""stroke:var(--xeno-chart-axis)"""
         & " stroke-width=""0.5""/>");
      for H in Row'Range loop
         declare
            Y   : Natural := Height;
            Tip : Unbounded_String :=
              To_Unbounded_String
                (To_String (Hours (H).Key) (9 .. 10) & ":00 UTC");
         begin
            for S in Series'Range loop
               declare
                  Bar : constant Natural := Series (S) (H) * Height / Peak;
               begin
                  Append (Tip, ", " & Labels (S).all & " " & Num (Series (S) (H)));
                  if Bar > 0 then
                     Y := Y - Bar;
                     Append
                       (Result,
                        "<rect x=""" & Num ((H - 1) * Width + 1) & """ y="""
                        & Num (Y) & """ width=""" & Num (Width - 2)
                        & """ height=""" & Num (Bar) & """ style=""fill:"
                        & Colors (S).all & """/>");
                  end if;
               end;
            end loop;
            Append
              (Result,
               "<rect x=""" & Num ((H - 1) * Width) & """ y=""0"" width="""
               & Num (Width) & """ height=""" & Num (Height)
               & """ fill=""transparent""><title>" & Esc (To_String (Tip))
               & "</title></rect>");
            if (H - 1) mod 6 = 0 then
               Append
                 (Result,
                  "<text x=""" & Num ((H - 1) * Width) & """ y="""
                  & Num (Height + 12) & """ font-size=""9"""
                  & " style=""fill:var(--xeno-chart-label)"">"
                  & To_String (Hours (H).Key) (9 .. 10) & "h</text>");
            end if;
         end;
      end loop;
      Append (Result, "</svg><div style=""font-size:.85em"">");
      for S in Series'Range loop
         Append
           (Result,
            "<span style=""margin-right:1em""><span style=""display:inline-"
            & "block;width:.8em;height:.8em;background:" & Colors (S).all
            & """></span> " & Esc (Labels (S).all) & "</span>");
      end loop;
      Append (Result, "</div>");
      return To_String (Result);
   end Chart;

   Memory_Labels : constant Names :=
     [new String'("VmRSS"), new String'("RssAnon"),
      new String'("heap in use")];
   Memory_Colors : constant Names :=
     [new String'("var(--xeno-chart-purple)"),
      new String'("var(--xeno-chart-orange)"),
      new String'("var(--xeno-chart-blue)")];
   Start_Color : constant String := "var(--xeno-chart-red)";

   --  Lines over time, on the same 48 hour columns as the bars above:
   --  the left edge is the start of the oldest hour, the right the end
   --  of the hour running.
   function Memory_Chart
     (Samples : Dasyure_Memory_Samples.Snapshot;
      Now     : Ada.Calendar.Time) return String
   is
      package MS renames Dasyure_Memory_Samples;
      subtype Big_Int is Long_Long_Integer;
      Width  : constant := 10;
      Height : constant := 110;
      Span   : constant Big_Int := Big_Int (Chart_Hours) * 3_600;
      Now_S  : constant Big_Int := MS.Unix_Seconds (Now);
      Right  : constant Big_Int := Now_S - Now_S mod 3_600 + 3_600;
      Left   : constant Big_Int := Right - Span;
      --  Two samples missed: the line breaks.
      Gap    : constant Big_Int := 2 * Big_Int (MS.Every) + 60;
      Peak   : Big_Int := 1;
      Shown  : Natural := 0;
      Starts : Natural := 0;
      type Hour_Peaks is array (1 .. Chart_Hours, Memory_Labels'Range)
        of Big_Int;
      Peaks  : Hour_Peaks := [others => [others => -1]];
      Lines  : Unbounded_String;
      Result : Unbounded_String;

      function Value (Item : MS.Sample; S : Positive) return Big_Int is
        (case S is
            when 1 => Item.Resident,
            when 2 => Item.Anonymous,
            when others => Item.Heap);

      function Inside (Item : MS.Sample) return Boolean is
        (Item.At_Time >= Left and then Item.At_Time < Right);

      function Tenths (N : Big_Int) return String is
        (Big (N / 10) & (if N mod 10 = 0 then "" else "." & Big (N mod 10)));

      function X (T : Big_Int) return String is
        (Tenths ((T - Left) * Big_Int (Chart_Hours * Width) * 10 / Span));

      function Y (V : Big_Int) return String is
        (Tenths (Big_Int (Height) * 10 - V * Big_Int (Height) * 10 / Peak));

      function MiB (V : Big_Int) return String is (Big (V / 2 ** 20));

      function Two (N : Big_Int) return String is
        ((if N < 10 then "0" else "") & Big (N));

      function Clock_Time (T : Big_Int) return String is
        (Two (T / 3_600 mod 24) & ":" & Two (T / 60 mod 60) & " UTC");
   begin
      for N in 1 .. Samples.Count loop
         declare
            Item : MS.Sample renames Samples.Items (N);
            H    : Positive;
         begin
            if Inside (Item) then
               Shown := Shown + 1;
               H := Positive ((Item.At_Time - Left) / 3_600 + 1);
               for S in Memory_Labels'Range loop
                  Peak := Big_Int'Max (Peak, Value (Item, S));
                  Peaks (H, S) := Big_Int'Max (Peaks (H, S), Value (Item, S));
               end loop;
            end if;
         end;
      end loop;

      --  Where a process started: a dashed mark.
      for N in 1 .. Samples.Count loop
         declare
            Item : MS.Sample renames Samples.Items (N);
         begin
            if Item.Started and then Inside (Item) then
               Starts := Starts + 1;
               Append
                 (Lines,
                  "<line x1=""" & X (Item.At_Time) & """ y1=""0"" x2="""
                  & X (Item.At_Time) & """ y2=""" & Num (Height)
                  & """ style=""stroke:" & Start_Color
                  & """ stroke-width=""1"" "
                  & "stroke-dasharray=""3 2""><title>started "
                  & Clock_Time (Item.At_Time) & "</title></line>");
            end if;
         end;
      end loop;

      --  One line per series, broken where samples are missing, at a
      --  start and where a value is unknown; a lone sample is a dot.
      for S in Memory_Labels'Range loop
         declare
            Points : Unbounded_String;
            Count  : Natural := 0;
            Last_T : Big_Int := 0;
            Dot_X, Dot_Y : Unbounded_String;

            procedure Close is
            begin
               if Count = 1 then
                  Append
                    (Lines,
                     "<circle cx=""" & To_String (Dot_X) & """ cy="""
                     & To_String (Dot_Y) & """ r=""1.5"" style=""fill:"
                     & Memory_Colors (S).all & """/>");
               elsif Count > 1 then
                  Append
                    (Lines,
                     "<polyline points=""" & To_String (Points)
                     & """ style=""fill:none;stroke:"
                     & Memory_Colors (S).all
                     & """ stroke-width=""1.2"" stroke-linejoin=""round""/>");
               end if;
               Points := Null_Unbounded_String;
               Count := 0;
            end Close;
         begin
            for N in 1 .. Samples.Count loop
               declare
                  Item : MS.Sample renames Samples.Items (N);
                  V    : constant Big_Int := Value (Item, S);
               begin
                  if not Inside (Item) or else V < 0 then
                     Close;
                  else
                     if Count > 0
                       and then (Item.Started
                                 or else Item.At_Time - Last_T > Gap
                                 or else Item.At_Time < Last_T)
                     then
                        Close;
                     end if;
                     Dot_X := To_Unbounded_String (X (Item.At_Time));
                     Dot_Y := To_Unbounded_String (Y (V));
                     Append
                       (Points,
                        (if Count = 0 then "" else " ")
                        & To_String (Dot_X) & "," & To_String (Dot_Y));
                     Count := Count + 1;
                     Last_T := Item.At_Time;
                  end if;
               end;
            end loop;
            Close;
         end;
      end loop;

      Append
        (Result,
         "<h4 class=""ui header"">Memory"
         & " <span style=""font-weight:normal;font-size:.8em;opacity:.7"">"
         & (if Shown = 0 then "no sample yet"
            else "peak " & MiB (Peak) & " MiB, a sample every "
              & Num (Natural (MS.Every) / 60) & " minutes")
         & "</span></h4>"
         & "<svg viewBox=""0 0 " & Num (Chart_Hours * Width) & " "
         & Num (Height + 14) & """ style=""width:100%;max-width:720px;"
         & "height:auto"" role=""img"" aria-label=""Memory"""
         & " data-samples=""" & Num (Shown) & """ data-starts="""
         & Num (Starts) & """>"
         & "<line x1=""0"" y1=""" & Num (Height) & """ x2="""
         & Num (Chart_Hours * Width) & """ y2=""" & Num (Height)
         & """ style=""stroke:var(--xeno-chart-axis)"""
         & " stroke-width=""0.5""/>");
      if Shown > 0 then
         --  The axis, in MiB: the peak at the top, half of it midway.
         for Level in 1 .. 2 loop
            declare
               At_Y : constant Natural := (Level - 1) * Height / 2;
            begin
               Append
                 (Result,
                  "<line x1=""0"" y1=""" & Num (At_Y) & """ x2="""
                  & Num (Chart_Hours * Width) & """ y2=""" & Num (At_Y)
                  & """ style=""stroke:var(--xeno-chart-grid)"""
                  & " stroke-width=""0.5"" "
                  & "stroke-dasharray=""2 2""/>"
                  & "<text x=""2"" y=""" & Num (At_Y + 9)
                  & """ font-size=""9"""
                  & " style=""fill:var(--xeno-chart-label)"">"
                  & MiB (Peak / Big_Int (Level)) & " MiB</text>");
            end;
         end loop;
      end if;
      Append (Result, Lines);

      --  The hours, as on the bars: the hour of day under every sixth,
      --  and each hour's highest values on hover.
      for H in 1 .. Chart_Hours loop
         declare
            Hour : constant Big_Int :=
              (Left / 3_600 + Big_Int (H) - 1) mod 24;
            Tip  : Unbounded_String :=
              To_Unbounded_String (Two (Hour) & ":00 UTC");
         begin
            if Peaks (H, 1) < 0 and then Peaks (H, 2) < 0
              and then Peaks (H, 3) < 0
            then
               Append (Tip, ", no sample");
            else
               for S in Memory_Labels'Range loop
                  Append
                    (Tip, ", " & Memory_Labels (S).all & " "
                     & (if Peaks (H, S) < 0 then "unknown"
                        else MiB (Peaks (H, S)) & " MiB"));
               end loop;
            end if;
            Append
              (Result,
               "<rect x=""" & Num ((H - 1) * Width) & """ y=""0"" width="""
               & Num (Width) & """ height=""" & Num (Height)
               & """ fill=""transparent""><title>" & Esc (To_String (Tip))
               & "</title></rect>");
            if (H - 1) mod 6 = 0 then
               Append
                 (Result,
                  "<text x=""" & Num ((H - 1) * Width) & """ y="""
                  & Num (Height + 12) & """ font-size=""9"""
                  & " style=""fill:var(--xeno-chart-label)"">"
                  & Two (Hour) & "h</text>");
            end if;
         end;
      end loop;
      Append (Result, "</svg><div style=""font-size:.85em"">");
      for S in Memory_Labels'Range loop
         Append
           (Result,
            "<span style=""margin-right:1em""><span style=""display:inline-"
            & "block;width:.8em;height:.8em;background:"
            & Memory_Colors (S).all & """></span> "
            & Esc (Memory_Labels (S).all) & "</span>");
      end loop;
      Append
        (Result,
         "<span style=""margin-right:1em""><span style=""display:inline-"
         & "block;width:0;height:.8em;border-left:2px dashed " & Start_Color
         & """></span> started</span></div>");
      return To_String (Result);
   end Memory_Chart;

   --  Tables ---------------------------------------------------------------

   function Table
     (Title : String; Head_1, Head_2 : String;
      Items : Pair_Vectors.Vector; Limit : Positive := 10) return String
   is
      Result : Unbounded_String;
      Shown  : Natural := 0;
   begin
      Append
        (Result,
         "<h4 class=""ui header"">" & Esc (Title) & "</h4>"
         & "<table class=""ui very compact celled unstackable table"">"
         & "<thead><tr><th>" & Esc (Head_1) & "</th><th class=""right "
         & "aligned"">" & Esc (Head_2) & "</th></tr></thead><tbody>");
      for Item of Items loop
         exit when Shown = Limit;
         Append
           (Result,
            "<tr><td style=""word-break:break-all""><code>"
            & Esc (To_String (Item.Key)) & "</code></td>"
            & "<td class=""right aligned"">" & Num (Item.Count) & "</td></tr>");
         Shown := Shown + 1;
      end loop;
      if Shown = 0 then
         Append (Result, "<tr><td colspan=""2"">Nothing.</td></tr>");
      end if;
      Append (Result, "</tbody></table>");
      return To_String (Result);
   end Table;

   --  The spool states kept in memory and their journal, read from
   --  counters: no file, no lock a worker waits on.
   function Memory_Tables return String is
      package MQ renames Dasyure_Spool_Queues;
      package GA renames Dasyure_Spool_Gauges;
      package J renames Dasyure_Spool_Journal;
      package IO renames Dasyure_Spool_IO.V2;
      Result : Unbounded_String;

      function Cell (Text : String) return String is
        ("<td class=""right aligned"">" & Text & "</td>");
   begin
      Append
        (Result,
         "<h4 class=""ui header"">Spool in memory</h4>"
         & "<table class=""ui very compact celled unstackable table"">"
         & "<thead><tr><th>state</th><th class=""right aligned"">messages"
         & "</th><th class=""right aligned"">queued</th>"
         & "<th class=""right aligned"">limit</th>"
         & "<th class=""right aligned"">bytes</th><th>doing</th>"
         & "<th class=""right aligned"">last progress</th></tr></thead>"
         & "<tbody>");
      for State in MQ.Memory_State loop
         declare
            Gauge : constant GA.Gauge :=
              (case State is
                 when MQ.Tmp        => GA.G_Tmp,
                 when MQ.Ingress    => GA.G_Ingress,
                 when MQ.Validation => GA.G_Validation,
                 when MQ.Ready      => GA.G_Ready,
                 when MQ.Local      => GA.G_Local,
                 when MQ.Lane_State =>
                   GA.Gauge'Val
                     (GA.Gauge'Pos (GA.G_Egress_0)
                      + MQ.Memory_State'Pos (State)
                      - MQ.Memory_State'Pos (MQ.Egress_0)));
            Quiet : constant Natural :=
              Dasyure_Spool_Watchdog.Quiet_For (Gauge);
         begin
            Append
              (Result,
               "<tr><td><code>" & GA.Name (Gauge) & " (memory)</code></td>"
               & Cell (Num (MQ.Places (State)))
               & Cell (Num (MQ.Queued (State)))
               & Cell (Num (MQ.Limit (State)))
               & Cell (Bytes (MQ.Bytes (State)))
               & "<td><code>" & GA.Operation_Name (GA.Current (Gauge))
               & "</code></td>"
               & Cell (if Quiet = 0 then "now" else Age (Duration (Quiet))
                       & " ago")
               & "</tr>");
         end;
      end loop;
      Append
        (Result,
         "</tbody></table>"
         & "<h4 class=""ui header"">Spool journal</h4>"
         & "<table class=""ui very compact celled unstackable table"">"
         & "<tbody>"
         & "<tr><td>segments on the disk</td>"
         & Cell (Num (J.Open_Segments)) & "</tr>"
         & "<tr><td>lines handed, not yet written</td>"
         & Cell (Num (J.Pending_Lines)) & "</tr>"
         & "<tr><td>HTTP tasks waiting on it now / most</td>"
         & Cell (Num (IO.Journal_Waiters_Now) & " / "
                 & Num (IO.Journal_Waiters_Max)) & "</tr>"
         & "<tr><td>publications turned away: tmp full</td>"
         & Cell (Num (IO.Publications (IO.Tmp_Full))) & "</tr>"
         & "<tr><td>publications turned away: journal unavailable</td>"
         & Cell (Num (IO.Publications (IO.Journal_Unavailable))) & "</tr>"
         & "<tr><td>publications handed to tmp's worker</td>"
         & Cell (Num (IO.Publications (IO.Handed_Over))) & "</tr>"
         & "<tr><td>lines written since the start</td>"
         & Cell (Big (J.Lines_Written)) & "</tr>"
         & "<tr><td>last fsync</td>"
         & Cell (Num (J.Last_Fsync_Ms) & " ms") & "</tr>"
         & "<tr><td>writer doing</td><td class=""right aligned""><code>"
         & GA.Operation_Name (GA.Current (GA.G_Journal)) & "</code></td></tr>"
         & "</tbody></table>");
      return To_String (Result);
   end Memory_Tables;

   --  The page -------------------------------------------------------------

   --  What the page shows from the disk: the spool's folders, the
   --  accounts, the instances.  Walking them over NFS takes seconds, so
   --  the stats flusher counts them (Count_Disk) and the page copies the
   --  last counts.
   type Disk_Snapshot is record
      Known        : Boolean := False;
      Taken        : Ada.Calendar.Time;
      Spool_Rows   : Count_Maps.Map;
      State_Totals : Count_Maps.Map;
      Oldest       : Ada.Calendar.Time;
      Users_HTML   : Unbounded_String;
      Stale_Users  : Natural := 0;
      Missing      : Natural := 0;
      Suspect      : Natural := 0;
      Tarpitted    : Natural := 0;
   end record;

   protected Disk_Counts is
      procedure Set (Value : Disk_Snapshot);
      function Get return Disk_Snapshot;
   private
      Current : Disk_Snapshot;
   end Disk_Counts;

   protected body Disk_Counts is
      procedure Set (Value : Disk_Snapshot) is
      begin
         Current := Value;
      end Set;
      function Get return Disk_Snapshot is (Current);
   end Disk_Counts;

   procedure Count_Disk (Config : Dasyure_Server_Config.Server_Config)
   is
      Base : constant String := To_String (Config.Basedir);
      Now  : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Spool_Root : constant String := Ada.Directories.Compose (Base, "spool");
      Counts : Disk_Snapshot;
      Ignored : Ada.Calendar.Time := Now;
   begin
      Counts.Oldest := Now;

      --  The spool: what each partition holds in each state.
      for Partition of Subdirectories (Spool_Root) loop
         for State of Subdirectories
           (Ada.Directories.Compose (Spool_Root, To_String (Partition.Key)))
         loop
            declare
               Name    : constant String := To_String (State.Key);
               Waiting : Boolean := False;
               Files   : Natural;
            begin
               for W of Waiting_States loop
                  Waiting := Waiting or else W.all = Name;
               end loop;
               Waiting := Waiting
                 or else (Name'Length = 8
                          and then Name (Name'First .. Name'First + 6)
                            = "egress-");
               Files := Count_Files
                 (Ada.Directories.Compose
                    (Ada.Directories.Compose
                       (Spool_Root, To_String (Partition.Key)), Name),
                  Counts.Oldest, Waiting);
               if Files > 0 then
                  Counts.Spool_Rows.Include
                    (To_String (Partition.Key) & " / " & Name, Files);
                  if Counts.State_Totals.Contains (Name) then
                     Counts.State_Totals.Replace
                       (Name, Counts.State_Totals.Element (Name) + Files);
                  else
                     Counts.State_Totals.Insert (Name, Files);
                  end if;
               end if;
            end;
         end loop;
      end loop;

      --  The accounts, and when each Home last moved.
      declare
         User_Root : constant String := Ada.Directories.Compose (Base, "user");
      begin
         for Account of Subdirectories (User_Root) loop
            declare
               UID  : constant String := To_String (Account.Key);
               Home : constant String :=
                 Ada.Directories.Compose (User_Root, UID);
               Head : constant String :=
                 Home & "/timeline-v1/home/head.json";
               Following : constant Natural :=
                 Count_Records (Ada.Directories.Compose (Home, "following"));
               Followers : constant Natural :=
                 Count_Records (Ada.Directories.Compose (Home, "followers"));
               Moved : constant Duration :=
                 (if Ada.Directories.Exists (Head)
                  then Now - Ada.Directories.Modification_Time (Head)
                  else Duration'Last);
               Stale : constant Boolean :=
                 Following > 0 and then Moved > 6.0 * 3_600.0;
            begin
               if Ada.Directories.Exists
                 (Ada.Directories.Compose (Home, "user.json"))
               then
                  if Stale then
                     Counts.Stale_Users := Counts.Stale_Users + 1;
                  end if;
                  Append
                    (Counts.Users_HTML,
                     "<tr" & (if Stale then " class=""warning""" else "")
                     & "><td>" & Esc (UID) & "</td><td class=""right "
                     & "aligned"">" & Num (Following) & "</td><td class="""
                     & "right aligned"">" & Num (Followers) & "</td><td>"
                     & (if Moved = Duration'Last then "never"
                        else Age (Moved) & " ago")
                     & "</td></tr>");
               end if;
            end;
         end loop;
      end;

      Counts.Missing := Missing_Hosts (Base);
      Counts.Suspect := Count_Files
        (Ada.Directories.Compose
           (Ada.Directories.Compose (Base, "dead-instance"), "suspect"),
         Ignored, False);
      Counts.Tarpitted := Count_Files
        (Ada.Directories.Compose (Base, "tarpit-accounts"), Ignored, False);
      Counts.Taken := Now;
      Counts.Known := True;
      Disk_Counts.Set (Counts);
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "stats.page",
            Event   => "disk-count-failed",
            Reason  => "exception",
            File    => "src/ui/dasyure_stats_report.adb",
            Line    => 1,
            Site    => "xulf-4b7e2d19-8c3a-4f60-a5d1-9e2c7b0f6a84",
            Extra   =>
              Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "next-flush"),
            Required_Fields => "exception,retry");
   end Count_Disk;

   procedure Add_Body_HTML
     (Config : Dasyure_Server_Config.Server_Config;
      Into   : in out Dasyure_Page.Page;
      Now    : Ada.Calendar.Time := Ada.Calendar.Clock)
   is
      Base : constant String := To_String (Config.Basedir);
      Counts : constant Disk_Snapshot := Disk_Counts.Get;
      --  When the disk counts were taken, under the tables that show them.
      Counted : constant String :=
        "<p class=""hint"">"
        & (if Counts.Known
           then "Counted " & Age (Now - Counts.Taken) & " ago; recounted "
             & "every five minutes."
           else "Not counted yet: the first count runs at start.")
        & "</p>";

      Stamps : Pair_Vectors.Vector;
      type Hour_Array is array (1 .. Chart_Hours) of Hour_Counts;
      Hours  : Hour_Array;
      This_Hour : constant Positive := Chart_Hours;
      Last_Hour : constant Positive := Chart_Hours - 1;

      Accepted, Rejected, Delivered, Failed, Errors, Warnings : Row;

      Day : Hour_Counts;
      Same_Hour_Sum : Natural := 0;
      Same_Hour_Days : Natural := 0;

      Disk : constant Dasyure_Host_Resources.Disk_Space :=
        Dasyure_Host_Resources.Disk (Base);
      Free_Percent : constant Float :=
        (if Disk.Known and then Disk.Total_Bytes > 0
         then 100.0 * Float (Disk.Free_Bytes) / Float (Disk.Total_Bytes)
         else 100.0);

      Result : Unbounded_String;
   begin
      for H in 1 .. Chart_Hours loop
         Stamps.Append
           (Pair'(To_Unbounded_String
               (Hour_Stamp (Now - Duration (Chart_Hours - H) * 3_600.0)), 0));
         Hours (H) := Read_Hour (To_String (Stamps (H).Key));
         Accepted (H)  := Sum (Hours (H), Inbound_Accepted);
         Rejected (H)  := Sum (Hours (H), Inbound_Rejected);
         Delivered (H) := Sum (Hours (H), Out_Delivered);
         Failed (H)    := Sum (Hours (H), Out_Failed);
         Errors (H)    := Sum (Hours (H), "error|");
         Warnings (H)  := Sum (Hours (H), "warn|");
      end loop;

      --  The last whole hour against the same hour on the seven days
      --  before; a day with nothing counted is a day before the counts.
      for D in 1 .. 7 loop
         declare
            Past : constant Hour_Counts :=
              Read_Hour
                (Hour_Stamp
                   (Now - 3_600.0 - Duration (D) * 86_400.0));
            Seen : constant Natural := Sum (Past, Inbound_Accepted);
         begin
            if not Past.Events.Is_Empty then
               Same_Hour_Sum := Same_Hour_Sum + Seen;
               Same_Hour_Days := Same_Hour_Days + 1;
            end if;
         end;
      end loop;

      --  The last day, merged, for the tables.
      for H in Chart_Hours - 23 .. Chart_Hours loop
         Merge (Day.Events, Hours (H).Events);
         for Kind in Host_Kind loop
            Merge (Day.Hosts (Kind), Hours (H).Hosts (Kind));
         end loop;
      end loop;

      declare
         Average : constant Float :=
           (if Same_Hour_Days = 0 then 0.0
            else Float (Same_Hour_Sum) / Float (Same_Hour_Days));
         Inbound_Total : constant Natural :=
           Total (Hours (Last_Hour).Hosts (Inbound));
         Duplicates : constant Natural :=
           Total (Hours (Last_Hour).Hosts (Duplicate));
         Waiting : constant Duration :=
           (if Counts.Known then Counts.Taken - Counts.Oldest else 0.0);
         Failing : Count_Maps.Map renames
           Hours (Last_Hour).Hosts (Outbound_Failed);
      begin
         Append
           (Result,
            "<div style=""display:grid;grid-template-columns:repeat(auto-fill,"
            & "minmax(190px,1fr));gap:.6em;margin-bottom:1.5em"">"
            & Tile ("Inbound, last hour",
                    Num (Accepted (Last_Hour)),
                    (if Same_Hour_Days = 0 then "no history yet"
                     else "usually " & Num (Natural (Average))
                       & " (" & Num (Same_Hour_Days) & " days)"),
                    Inbound_Light (Accepted (Last_Hour), Average))
            & Tile ("Errors this hour", Num (Errors (This_Hour)),
                    Num (Warnings (This_Hour)) & " warnings",
                    Errors_Light (Errors (This_Hour)))
            & Tile ("Oldest waiting job",
                    (if Waiting < 1.0 then "none" else Age (Waiting)),
                    "ingress, validation, ready, egress, local",
                    Waiting_Light (Waiting))
            & Tile ("Outbound failed, last hour",
                    Pct (Percent (Failed (Last_Hour),
                                  Delivered (Last_Hour) + Failed (Last_Hour))),
                    Num (Failed (Last_Hour)) & " of "
                    & Num (Delivered (Last_Hour) + Failed (Last_Hour))
                    & (if Natural (Failing.Length) = 1
                       then ", all to " & Esc (Count_Maps.Key (Failing.First))
                       else ""),
                    Outbound_Light (Delivered (Last_Hour), Failed (Last_Hour),
                                    Natural (Failing.Length)))
            & Tile ("Duplicates, last hour",
                    Pct (Percent (Duplicates, Inbound_Total)),
                    Num (Duplicates) & " of " & Num (Inbound_Total)
                    & " sent again",
                    Duplicates_Light (Inbound_Total, Duplicates))
            & Tile ("Free disk",
                    (if Disk.Known then Pct (Free_Percent) else "unknown"),
                    (if Disk.Known
                     then Bytes (Disk.Free_Bytes) & " of "
                       & Bytes (Disk.Total_Bytes)
                     else ""),
                    (if Disk.Known then Disk_Light (Free_Percent)
                     else Unknown))
            & Tile ("Homes standing still", Num (Counts.Stale_Users),
                    "accounts that follow someone, no Home write in 6 h",
                    Stale_Light (Counts.Stale_Users))
            & "</div>");
      end;

      Append
        (Result,
         Chart ("Inbound", Inbound_Labels, Inbound_Colors,
                [Accepted, Rejected], Stamps)
         & Chart ("Outbound", Outbound_Labels, Outbound_Colors,
                  [Delivered, Failed], Stamps)
         & Chart ("Errors and warnings", Problem_Labels, Problem_Colors,
                  [Errors, Warnings], Stamps)
         & Memory_Chart (Dasyure_Memory_Samples.Recent, Now));

      declare
         Problems : Count_Maps.Map;
         Rejects  : Count_Maps.Map;
      begin
         for Position in Day.Events.Iterate loop
            declare
               Key : constant String := Count_Maps.Key (Position);
            begin
               if Key'Length > 5
                 and then (Key (Key'First .. Key'First + 5) = "error|"
                           or else Key (Key'First .. Key'First + 4) = "warn|")
               then
                  Problems.Insert (Key, Count_Maps.Element (Position));
               end if;
               if Ada.Strings.Fixed.Index (Key, Inbound_Rejected) > 0 then
                  Rejects.Insert
                    (Key (Ada.Strings.Fixed.Index (Key, Inbound_Rejected)
                          + Inbound_Rejected'Length .. Key'Last),
                     Count_Maps.Element (Position));
               end if;
            end;
         end loop;
         Append
           (Result,
            Table ("Errors and warnings, last 24 h",
                   "level | context | event | reason", "count",
                   Sorted (Problems), 30)
            & Table ("Hosts failing outbound, last 24 h", "host", "failures",
                     Sorted (Day.Hosts (Outbound_Failed)))
            & Table ("Hosts sending again, last 24 h", "host", "duplicates",
                     Sorted (Day.Hosts (Duplicate)))
            & Table ("Inbound refused, last 24 h", "reason", "count",
                     Sorted (Rejects))
            & Memory_Tables
            & Table ("Spool by state", "state", "jobs",
                     Sorted (Counts.State_Totals), 30)
            & Table ("Spool by partition", "partition / state", "jobs",
                     Sorted (Counts.Spool_Rows), 60)
            & Counted);
      end;

      Append
        (Result,
         "<h4 class=""ui header"">Accounts</h4>"
         & "<table class=""ui very compact celled unstackable table"">"
         & "<thead><tr><th>account</th><th class=""right aligned"">"
         & "following</th><th class=""right aligned"">followers</th>"
         & "<th>last Home write</th></tr></thead><tbody>"
         & To_String (Counts.Users_HTML) & "</tbody></table>" & Counted);

      begin
         Append
           (Result,
            "<h4 class=""ui header"">Instances and process</h4>"
            & "<table class=""ui very compact celled unstackable table"">"
            & "<tbody>"
            & "<tr><td>missing hosts</td><td class=""right aligned"">"
            & Num (Counts.Missing)
            & "</td></tr>"
            & "<tr><td>suspect instances</td><td class=""right aligned"">"
            & Num (Counts.Suspect)
            & "</td></tr>"
            & "<tr><td>accounts in the tarpit</td><td class=""right "
            & "aligned"">"
            & Num (Counts.Tarpitted)
            & "</td></tr>"
            & "<tr><td>build</td><td class=""right aligned""><code>"
            & Esc (Dasyure_Version.Build) & "</code></td></tr>"
            & "<tr><td>up for</td><td class=""right aligned"">"
            & Age (Now - Started_At) & "</td></tr>"
            & "<tr><td>memory in use</td><td class=""right aligned"">"
            & Bytes (Dasyure_Host_Resources.Resident_Bytes)
            & "</td></tr>"
            & Heap_Row
            & "</tbody></table>"
            & "<p class=""hint"">Counts are kept by the hour, UTC, for "
            & Num (Retention_Days) & " days. The page reloads every "
            & "minute.</p>");
      end;

      Dasyure_Page.Add (Into, Result);
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "stats.page",
            Event   => "render-failed",
            Reason  => "exception",
            File    => "src/ui/dasyure_stats_report.adb",
            Line    => 1,
            Site    => "xulf-6dcc5195-da96-4bd0-8d7a-3674febb8fdd",
            Extra   =>
              Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "next-reload"),
            Required_Fields => "exception,retry");
         Dasyure_Page.Add
           (Into, "<div class=""ui warning message"">The statistics could not "
            & "be read.</div>");
   end Add_Body_HTML;

end Dasyure_Stats_Report;
