with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Unbounded;

with Stabbypossum_Spool_Helpers;

package Stabbypossum_Spool_IO.V2 is
   subtype V2_State is Stabbypossum_Spool_Helpers.V2_Spool_State;
   subtype V2_Worker_Folder is Stabbypossum_Spool_Helpers.V2_Worker_Folder;
   subtype V2_Final_State is Stabbypossum_Spool_Helpers.V2_Final_State;
   subtype V2_Reason is Stabbypossum_Spool_Helpers.V2_Transition_Reason;
   subtype V2_Timestamp is Stabbypossum_Spool_Helpers.V2_Timestamp;
   --  A worker reads one folder; the folder is the stage.
   subtype V2_Stage is Stabbypossum_Spool_Helpers.V2_Worker_Folder;

   type Partition_Handle is private;
   type Physical_Job is private;

   type Open_Status is
     (Partition_Opened,
      Invalid_Partition,
      Partition_IO_Failure);

   type Publish_Status is
     (Control_Published,
      Control_Already_Exists,
      Admission_Source_Full,
      Admission_Global_Full,
      Invalid_Publication,
      Publication_IO_Failure,
      Publication_Ambiguous,
      --  tmp in memory (doc/spool-memory.md, "Into tmp"): the journal is
      --  stuck, too many HTTP tasks wait on it, or the line was not
      --  taken or was refused -- try again later, nothing was kept;
      Publication_Busy,
      --  the line was handed but not durable within the producer's
      --  budget: the message is tmp's worker's now, which settles it;
      --  the producer is told to try again, and its marker is left;
      Publication_Pending,
      --  the server has not started its spool yet;
      Publication_Starting,
      --  a batch is open in this task (Begin_Batch): the line is handed,
      --  the message waits in the batch, which End_Batch (or every 64th)
      --  settles; its marker is the batch's to name.
      Publication_Batched);

   type Claim_Status is
     (No_Eligible_Control,
      Control_Claimed,
      Invalid_Control_Quarantined,
      Claim_IO_Failure);

   type Transition_Status is
     (Transition_Succeeded,
      Transition_Source_Missing,
      Transition_Target_Exists,
      Transition_Invalid,
      Transition_IO_Failure,
      Transition_Ambiguous,
      --  A lane at its limit refused the place without waiting: nothing
      --  moved, the job is still the caller's.
      Transition_Target_Full);

   procedure Open_Partition
     (Base       : String;
      Partition  : String;
      Generation : String;
      Handle     : out Partition_Handle;
      Status     : out Open_Status);

   --  A handle on a partition that is already on the disk, for the
   --  folders' threads: nothing is created and nothing is read, so a
   --  thread can take one for every partition at every pass.  A folder
   --  that is not there is an empty folder.
   procedure Attach_Partition
     (Base       : String;
      Partition  : String;
      Generation : String;
      Handle     : out Partition_Handle;
      Status     : out Open_Status);

   function Is_Open (Partition : Partition_Handle) return Boolean;
   function Partition_Name (Partition : Partition_Handle) return String;
   function Generation (Partition : Partition_Handle) return String;
   function Logical_Presence
     (Partition  : Partition_Handle;
      Logical_ID : String)
      return Stabbypossum_Spool_Helpers.V2_Logical_Presence;

   procedure Reserve_Logical_Publication
     (Partition  : Partition_Handle;
      Logical_ID : String;
      Decision   : out Stabbypossum_Spool_Helpers.V2_Logical_Decision);

   procedure Register_Logical_Publication
     (Partition  : Partition_Handle;
      Logical_ID : String;
      Presence   : Stabbypossum_Spool_Helpers.V2_Logical_Presence;
      Queue_ID   : String := "");

   --  Logical_ID: the identity the publisher reserved, if any.  With tmp
   --  in memory the publication names it (the marker rewritten from
   --  pending to the queue id) once its line is durable and before the
   --  message is put into tmp's queue, so nothing can have ended it yet.
   procedure Publish_Control
     (Partition  : in out Partition_Handle;
      Queue_ID   : String;
      Due_Us     : V2_Timestamp;
      Target     : V2_State;
      Reason     : V2_Reason;
      Payload    : String;
      Status     : out Publish_Status;
      Logical_ID : String := "");

   --  Whether a publication names its identity itself (tmp in memory).
   function Publication_Names_Identity return Boolean;

   --  Claim the next control for one stage of the pipeline.  Which
   --  controls a stage may take is V2_Can_Claim's answer and not this
   --  procedure's, so the rule has one statement and the runtime asks
   --  it.  Now_Us only matters to V2_Ready, the one stage with a
   --  due date to respect; the others ignore it.
   --
   --  The control is not moved: a crash leaves it where it is and the
   --  stage runs again, so every job must be safe to run twice.
   procedure Claim
     (Partition : in out Partition_Handle;
      Stage     : V2_Stage;
      Now_Us    : V2_Timestamp;
      Status    : out Claim_Status;
      Job       : out Physical_Job);

   --  The same, and for a timed folder the earliest hour, after Now_Us,
   --  at which a control it holds falls due: 0 when it holds none.  Its
   --  thread sleeps until then, or until something lands in the folder.
   procedure Claim
     (Partition   : in out Partition_Handle;
      Stage       : V2_Stage;
      Now_Us      : V2_Timestamp;
      Status      : out Claim_Status;
      Job         : out Physical_Job;
      Next_Due_Us : out V2_Timestamp);

   --  Give a claimed control back to the scheduler without moving it.
   --  The claim is memory only and the file was never touched, so the
   --  control simply becomes claimable again and the stage runs it
   --  once more -- which is safe because every job is idempotent.
   --  Without this a stage that raises leaves the claim held forever:
   --  held claims also block the index rebuild, so the control would
   --  stay invisible until the process restarts.
   --  A job of a memory state goes back into its state's queue, on the
   --  place it still holds; a folder's job needs nothing, its file never
   --  left.  Either way the job is no longer claimed after, so a second
   --  Abandon of the same job does nothing.
   procedure Abandon
     (Partition : Partition_Handle;
      Job       : in out Physical_Job);

   function Is_Claimed (Job : Physical_Job) return Boolean;
   function Queue_ID (Job : Physical_Job) return String;
   function State (Job : Physical_Job) return V2_State;
   function Due_Us (Job : Physical_Job) return V2_Timestamp;
   function Payload (Job : Physical_Job) return String;

   procedure Replace_Claimed
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Payload   : String;
      Status    : out Transition_Status);

   procedure Move_Claimed
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Target    : V2_State;
      Reason    : V2_Reason;
      Due_Us    : V2_Timestamp;
      Status    : out Transition_Status);

   --  Move a claimed control and replace its content in one step: the new
   --  control is written under tmp, renamed into the target, and only then
   --  is the source removed.  A stage that rewrites what it moves (the
   --  sanitizer) never leaves a half-done control in its source directory.
   procedure Move_Claimed_With_Payload
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Payload   : String;
      Target    : V2_State;
      Reason    : V2_Reason;
      Due_Us    : V2_Timestamp;
      Status    : out Transition_Status);

   procedure Acknowledge
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Status    : out Transition_Status);

   --  Build the layout this release expects, for every partition already
   --  on disk, and drain the directories earlier releases used into the
   --  ones they became.  This is the first thing that touches the spool at
   --  startup, before any folder has a thread: like mkdir -p it creates
   --  what is missing and leaves alone a partition that is already in
   --  shape, so nothing that comes after has to cope with an older layout.
   --
   --  It also clears what a process that stopped half way through a
   --  write left behind: a staging file is a write in progress while a
   --  thread runs and a dead one before any does, so this is the only
   --  moment it can be told apart.  It never fails startup on its own; a
   --  partition it cannot repair is reported.
   procedure Normalize_Layout
     (Base       : String;
      Generation : String;
      Now_Us     : V2_Timestamp);

   --  Controls an earlier release left in the one egress folder and the
   --  one deferred folder move into the lanes of their destinations.
   --  Normalize_Layout does it at start; this is the same sweep for the
   --  queue loop to repeat while an old folder is there, so a control
   --  whose move failed is not left waiting for the next start.
   procedure Move_Old_Door_Into_Lanes
     (Base       : String;
      Generation : String);

   function Run_Phase_Two_Selftest (Base : String) return Boolean;

   ------------------------------------------------------------------------
   --  The memory states (doc/spool-memory.md).
   --
   --  Once Start_Memory has run, ingress, validation, ready and local are
   --  queues in memory with a journal: no folder of theirs is listed or
   --  written while the server runs, and a move into, inside or out of
   --  them is a queue move and a journal line.  Before it -- the command
   --  line tools and the folder selftests -- they are folders as before.

   function Is_Memory_State (State : V2_State) return Boolean;
   function Memory_Active return Boolean;

   --  Said once, before HTTP starts, by the server process: from then on
   --  a publication made before the memory states are active is refused
   --  ("spool starting") instead of written as a tmp file, which the tmp
   --  worker's one listing of its legacy folders could miss.  A command
   --  line tool never says it, and writes tmp files as before.
   procedure Set_Server_Mode;
   function In_Server_Mode return Boolean;

   --  Whether the publication waiting on the journal now runs in an HTTP
   --  task: said once by each HTTP task as it starts.
   procedure Set_HTTP_Task;

   --  Test-only: the places a test caps memory states at
   --  (STABBYPOSSUM_FAULT_CAPS), applied once by the spool's start
   --  before any worker runs.  Production sets nothing.
   procedure Apply_Test_Caps;

   --  For the stats page and the gauge line: HTTP tasks waiting on the
   --  journal now, and the most there have been.
   function Journal_Waiters_Now return Natural;
   function Journal_Waiters_Max return Natural;

   --  At most this many HTTP tasks wait on the journal at once (a quarter
   --  of the 16 of the HTTP server); past it a publication is turned away.
   Max_HTTP_Journal_Waiters : constant := 4;

   --  Publications into tmp turned away for a full tmp, for a journal
   --  stuck, busy or refusing, and handed to tmp's worker when the
   --  budget ran out: counts since the start, for the stats page.
   type Publication_Event is (Tmp_Full, Journal_Unavailable, Handed_Over);
   function Publications (Event : Publication_Event) return Natural;

   --  A lane's worker, after each turn: when the lane was seen at its
   --  limit (Places >= Limit - 1 at the end of a turn: a producer was
   --  refused then, or could have been) and is now down to half, its
   --  room is woken to take back what it passed over.  Was_Full is the
   --  lane worker's own variable.
   procedure Note_Lane_Turn
     (Lane     : Stabbypossum_Spool_Helpers.V2_Lane;
      Was_Full : in out Boolean);

   --  One listing of a timed folder of one partition: every control due
   --  now is read once and handed to Visit, oldest first; Visit moves it
   --  or leaves it (a folder control needs no giving back).  Stop ends
   --  the walk.  Next_Due_Us is the earliest hour not yet come, 0 if none.
   --  The room of a full lane passes over its outputs this way, reading
   --  each once a pass rather than once per control promoted.
   procedure Walk_Due
     (Partition   : in out Partition_Handle;
      Stage       : V2_Stage;
      Now_Us      : V2_Timestamp;
      Visit       : not null access procedure
        (Job : in out Physical_Job; Stop : out Boolean);
      Next_Due_Us : out V2_Timestamp;
      Listed      : out Boolean);

   --  A fan-out job publishes many messages at once: between Begin_Batch
   --  and End_Batch, in this task, an internal publication into tmp hands
   --  its line and does not wait; every 64 lines, and at End_Batch, one
   --  wait for the last line settles them all, and each message is
   --  finished by its own line's outcome: durable, queued and its marker
   --  named; refused, its place and marker given back (OK False); still
   --  pending when the internal budget ran out, handed to tmp's worker.
   --  HTTP tasks never batch.  doc/spool-memory.md, "A batch publication
   --  for fan-out jobs".
   procedure Begin_Batch;
   procedure End_Batch (OK : out Boolean);

   --  A worker about to take its next job settles a batch an exception
   --  left open in its task.
   procedure Settle_Open_Batch;

   --  A message taken from tmp that a publisher handed over before its
   --  line was settled.
   function Settle_Pending (Job : Physical_Job) return Boolean;

   --  The tmp worker settles such a message: waits for its line (bounded
   --  waits, each one that runs out said).  Durable: True, the message is
   --  routed as any other.  Refused: False, its place is given back and
   --  the job is let go; the caller lets its marker go.
   function Settle (Job : in out Physical_Job) return Boolean;

   --  What the journal writer starts with.
   type Writer_Start is record
      Segment  : Positive := 1;
      First    : Long_Long_Integer := 1;
      Next_Seq : Long_Long_Integer := 1;
      Holding  : Natural := 0;
   end record;

   --  Reads the journal, puts every message back in the state its lines
   --  say, settles the moves a stop cut in half (a source file left after
   --  its message entered memory is removed; a staging file whose Gone
   --  line is written is renamed into its folder; one whose line is not
   --  is removed), writes the live messages as one new segment and
   --  removes the old ones.  One thread, before the writer and every
   --  worker start.  On failure nothing is started and the caller tries
   --  again.
   procedure Start_Memory
     (Base       : String;
      Generation : String;
      Writer     : out Writer_Start;
      Success    : out Boolean);

   --  The oldest message of a memory state, waiting up to Wait: the
   --  state's worker's only way to find work.
   procedure Take
     (Stage     : V2_Stage;
      Wait      : Duration;
      Partition : out Partition_Handle;
      Job       : out Physical_Job;
      Got       : out Boolean);

   --  The control files an earlier release left in a memory state's
   --  folders, taken into that state's queue by that state's worker, a
   --  batch at a time: each one written into the journal, the batch made
   --  durable, then each file removed and its message queued.
   type Legacy_Cursor is limited private;

   procedure Drain_Legacy
     (Cursor : in out Legacy_Cursor;
      Stage  : V2_Stage;
      Budget : Positive;
      Moved  : out Natural;
      Done   : out Boolean);

private
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type Partition_Handle is record
      Base       : Text;
      Root       : Text;
      Name       : Text;
      Generation : Text;
      Valid      : Boolean := False;
   end record;

   type Physical_Job is record
      Queue_ID     : Text;
      State_Value  : V2_State := Stabbypossum_Spool_Helpers.V2_Tmp;
      Due_Value    : V2_Timestamp := 0;
      Payload_Data : Text;
      Valid        : Boolean := False;
      --  Held from a memory state's queue: the journal line that is its
      --  record, and the bytes its place was taken for.
      In_Memory    : Boolean := False;
      Record_Seq   : Long_Long_Integer := 0;
      Bytes        : Long_Long_Integer := 0;
      Settle_Pending : Boolean := False;
   end record;

   package Legacy_Paths is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   type Legacy_Cursor is limited record
      Listed     : Boolean := False;
      Paths      : Legacy_Paths.Vector;
      Partitions : Legacy_Paths.Vector;
      Next       : Positive := 1;
   end record;
end Stabbypossum_Spool_IO.V2;
