with Ada.Calendar;
with Ada.Strings.Unbounded;

--  The process's memory every five minutes, for the Stats page's Memory
--  chart: the heap in use (mallinfo2), VmRSS and RssAnon.
--
--  The samples of the last 48 hours are kept in memory, in one ring, and
--  on disk in stats/memory.txt under the data directory, one line per
--  sample, appended and fsynced as each is taken: a crash, the memory
--  running out among them, loses the five minutes being measured and
--  nothing before, and a restart reads the file back.  The first sample
--  of every process carries a start mark, which the chart draws.
--
--  One task writes, the stats flusher: Load once, then Add every
--  Every.  The page reads a copy of the ring, taken under the ring's own
--  protected object, which holds no I/O.
package Stabbypossum_Memory_Samples is

   Every : constant Duration := 300.0;
   Keep  : constant Duration := 48.0 * 3_600.0;

   --  576 samples in 48 hours, and room for the extra sample each
   --  restart takes.
   Capacity : constant := 640;

   type Sample is record
      At_Time   : Long_Long_Integer := 0;    --  seconds since 1970, UTC
      Heap      : Long_Long_Integer := -1;   --  bytes, -1 unknown
      Resident  : Long_Long_Integer := -1;   --  VmRSS
      Anonymous : Long_Long_Integer := -1;   --  RssAnon
      Started   : Boolean := False;          --  a process's first sample
   end record;

   type Sample_Array is array (1 .. Capacity) of Sample;

   --  Items (1 .. Count), oldest first.
   type Snapshot is record
      Count : Natural := 0;
      Items : Sample_Array;
   end record;

   function Unix_Seconds (T : Ada.Calendar.Time) return Long_Long_Integer;

   --  basedir/stats/memory.txt
   function Path (Base : String) return String;

   --  What the writer knows of its file.
   type Writer is limited private;

   --  The file read back into the ring (what is older than Keep, and a
   --  line a crash cut short, dropped), and written again whole with what
   --  was kept.  Never raises; a failure is logged at ERROR and the next
   --  Add writes the file whole.
   procedure Load
     (Into : in out Writer;
      Base : String;
      Now  : Ada.Calendar.Time := Ada.Calendar.Clock);

   --  One sample into the ring and onto the file, fsynced.  Never raises;
   --  a failure is logged at ERROR and the next Add writes the file whole.
   procedure Add (Into : in out Writer; Item : Sample);

   --  The process's memory now.
   function Measure
     (Started : Boolean;
      Now     : Ada.Calendar.Time := Ada.Calendar.Clock) return Sample;

   --  A copy of the ring, for the page.  No I/O.
   function Recent return Snapshot;

   --  The file's format, both ways, for the selftest: a line is
   --  "seconds<TAB>heap<TAB>vmrss<TAB>rssanon<TAB>start|-".  Parse keeps
   --  what is younger than Keep at Now, the newest Capacity at most, and
   --  only lines ended by a line feed.
   function Image (Item : Sample) return String;
   function Parse
     (Text : String;
      Now  : Ada.Calendar.Time;
      Bad  : out Natural) return Snapshot;

private

   type Writer is limited record
      Lines : Natural := 0;       --  lines in the file
      Whole : Boolean := True;    --  the next write replaces the file
      Base  : Ada.Strings.Unbounded.Unbounded_String;
   end record;

end Stabbypossum_Memory_Samples;
