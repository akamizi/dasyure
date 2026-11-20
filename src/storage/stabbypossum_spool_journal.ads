--  The journal of the spool's memory states (doc/spool-memory.md): one
--  append-only record, written by one task, read only at start-up.
--
--  A worker hands a line to the writer and goes on; the writer gathers
--  what was handed while it wrote the last batch and writes it with one
--  write and one fsync.  A worker that must know its line is on the disk
--  -- because the next thing it does removes the other copy of the
--  message -- waits for it, a bounded wait at a time.
--
--  The journal is a series of segment files.  The writer counts, per
--  segment, the lines that are still some message's record; a segment
--  whose count and every older segment's count are zero holds nothing
--  anybody needs and is removed.  Nothing else is kept: the writer does
--  not know which message is where.
--
--  The writer is the one object every memory state's worker shares, and
--  only to hand it lines and wait for them to be durable.

with Ada.Containers.Indefinite_Vectors;

package Stabbypossum_Spool_Journal is

   subtype Seq is Long_Long_Integer range 0 .. Long_Long_Integer'Last;

   --  Lines handed and not yet written, at most.  A full buffer makes a
   --  Submit wait, a bounded wait, and then refuse.
   Max_Pending_Bytes : constant := 32 * 1024 * 1024;

   --  A segment is closed and a new one begun past this size.
   Segment_Limit_Bytes : constant := 16 * 1024 * 1024;

   --  A segment with lines is closed after this long, so the lines of
   --  ended messages leave the disk soon after (a purge relies on it).
   Rotate_After : constant Duration := 5.0;

   --  Segments kept at most; past it the last one keeps growing and the
   --  writer says so.
   Max_Segments : constant := 20_000;

   function Directory (Base : String) return String;
   function Staging_Directory (Base : String) return String;

   --  Hands one line to the writer.  Line is a JSON object, "{...}"; the
   --  writer writes it as {"s":<Ticket>,...}.  Prev is the number of the
   --  line that was the message's record until now, 0 if none; Holds says
   --  whether this line is the message's record from now on.
   procedure Submit
     (Line     : String;
      Prev     : Seq;
      Holds    : Boolean;
      Wait     : Duration;
      Ticket   : out Seq;
      Accepted : out Boolean);

   --  What became of the line Ticket, waiting up to Wait for it to be
   --  settled.  Durable_Line: it is on the disk.  Refused_Line: the
   --  writer gave its batch up -- it is not on the disk and never will
   --  be, so the step it was for did not happen and is the caller's to
   --  try again.  Pending_Line: not settled yet; ask again.
   type Outcome is (Durable_Line, Refused_Line, Pending_Line);

   procedure Await
     (Ticket : Seq;
      Wait   : Duration;
      Result : out Outcome);

   ---------------------------------------------------------------------
   --  Start-up, one thread, before the writer and the workers.

   package Line_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   --  Every line of every segment, oldest segment first.  Complete is
   --  False for a last line cut short by a crash.
   procedure Read_All
     (Base         : String;
      Visit        : not null access procedure
        (Line : String; Complete : Boolean);
      Last_Segment : out Natural;
      Success      : out Boolean);

   --  Writes Lines as the new segment Last_Segment + 1, numbered from
   --  First_Seq, makes it durable, then removes every older segment.
   --  On success the journal is that one segment, and the writer will
   --  append to it.
   procedure Write_Checkpoint
     (Base         : String;
      Last_Segment : Natural;
      First_Seq    : Seq;
      Lines        : Line_Vectors.Vector;
      Segment      : out Positive;
      Success      : out Boolean);

   --  For the stats page and the gauge line, atomic cells read without
   --  any lock (each written by one owner: the writer task, or Hand_Off
   --  inside its own operations): the
   --  segments on the disk, the lines written since the start, how long
   --  the last fsync took, and the lines handed and not yet written.
   function Open_Segments return Natural;
   function Lines_Written return Long_Long_Integer;
   function Last_Fsync_Ms return Natural;
   function Pending_Lines return Natural;

   --  How long the batch being written has been at it, 0.0 while the
   --  writer waits for lines: read by a publication from HTTP, which
   --  turns away at once when the journal is stuck.
   function Busy_For return Duration;

   --  The writer: started once the checkpoint is written, on that
   --  segment, numbering from Next_Seq; Holding is how many of the
   --  checkpoint's lines are records (all of them).
   task type Writer is
      entry Start
        (Base     : String;
         Segment  : Positive;
         First    : Seq;
         Next_Seq : Seq;
         Holding  : Natural);
   end Writer;

end Stabbypossum_Spool_Journal;
