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
      Publication_Ambiguous);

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
      Transition_Ambiguous);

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

   procedure Publish_Control
     (Partition : in out Partition_Handle;
      Queue_ID  : String;
      Due_Us    : V2_Timestamp;
      Target    : V2_State;
      Reason    : V2_Reason;
      Payload   : String;
      Status    : out Publish_Status);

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
   procedure Abandon
     (Partition : Partition_Handle;
      Job       : Physical_Job);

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
   end record;
end Stabbypossum_Spool_IO.V2;
