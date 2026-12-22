with Ada.Strings.Unbounded;

with Dasyure_JSON;

with Dasyure_Spool_Envelope.V2;
with Dasyure_Spool_Envelope_Helpers;
with Dasyure_Spool_Helpers;
with Dasyure_Spool_IO.V2;

package Dasyure_Durable_Spool.V2 is
   type Queue_Handle is private;
   type Claimed_Job is private;

   type Open_Status is
     (Queue_Ready,
      Invalid_Queue,
      Queue_IO_Failure,
      Queue_Ambiguous);

   type Publication_Status is
     (Published,
      Already_Present,
      Previously_Quarantined,
      Invalid_Input,
      Too_Large,
      Admission_Source_Full,
      Admission_Global_Full,
      IO_Failure,
      Ambiguous_IO,
      --  Overload (doc/spool-memory.md): the identity is being published
      --  and is not durable yet, the journal is stuck or busy, or the
      --  budget ran out and the message was handed to tmp's worker.
      --  Nothing to retry here; the sender tries again later.
      Try_Again,
      --  The server's spool has not started yet.
      Spool_Starting);

   type Business_Claim_Status is
     (No_Eligible_Job,
      Job_Ready,
      Invalid_Job_Quarantined,
      Spool_IO_Failure);

   type Completion_Status is
     (Completion_Succeeded,
      Completion_Invalid,
      Completion_IO_Failure,
      Completion_Ambiguous);

   function Current_Unix_Microseconds
     return Dasyure_Spool_Helpers.V2_Timestamp;

   --  Allocate an order key from the same process-wide monotonic allocator
   --  used for physical spool jobs.  Synchronous domain operations must not
   --  synthesize a timestamp key: two mutations in one microsecond still
   --  need distinct, ordered identities.
   procedure Reserve_Order_Key
     (Order_Key : out Dasyure_Spool_Helpers.V2_Queue_ID_String;
      Success   : out Boolean)
   with
     Post =>
       (if Success then
          Dasyure_Spool_Helpers.Valid_V2_Queue_ID (Order_Key));

   --  Open and recover one typed partition.  Generation is a process-owned
   --  queue-format identifier; callers cannot supply a path or partition.
   procedure Open_Queue
     (Base       : String;
      Scope      : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      UID        : String;
      Generation : String;
      Now_Us     : Dasyure_Spool_Helpers.V2_Timestamp;
      Queue      : out Queue_Handle;
      Status     : out Open_Status);

   --  Open one materialized local-delivery partition through its typed
   --  timeline identity.  No filesystem path or physical partition name is
   --  accepted at this boundary.
   procedure Open_Local_Queue
     (Base       : String;
      UID        : String;
      Timeline   : Dasyure_Spool_Helpers.V2_Local_Timeline;
      Generation : String;
      Now_Us     : Dasyure_Spool_Helpers.V2_Timestamp;
      Queue      : out Queue_Handle;
      Status     : out Open_Status);

   function Is_Ready (Queue : Queue_Handle) return Boolean;

   --  Activation-only ambiguity resolution: reports, from the disk, whether
   --  the identity is already held, without republishing.
   procedure Resolve_Imported_Publication
     (Queue : in out Queue_Handle;
      Logical_ID : String;
      Status : out Publication_Status);

   procedure Publish_Verified_Input_Raw
     (Queue           : in out Queue_Handle;
      Raw_Body        : String;
      Safe_Request    : Dasyure_JSON.Value;
      Content_Type    : String;
      Verified_Key_ID : String;
      Logical_ID      : String;
      Due_Us          : Dasyure_Spool_Helpers.V2_Timestamp;
      Queue_ID        : out Ada.Strings.Unbounded.Unbounded_String;
      Status          : out Publication_Status);

   --  This enum-bearing operation is the internal typed boundary used only
   --  by the named constructors in Dasyure_Queue_Publisher.  There is no
   --  source/trust boolean and no caller-controlled kind string.
   procedure Publish_Canonical
     (Queue           : in out Queue_Handle;
      Kind            : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      Principal_UID   : String;
      Data            : Dasyure_JSON.Value;
      Logical_ID      : String;
      Due_Us          : Dasyure_Spool_Helpers.V2_Timestamp;
      Source          : Dasyure_Spool_Envelope_Helpers.Envelope_Source :=
        Dasyure_Spool_Envelope_Helpers.Internal_Source;
      Verified_Key_ID : String := "";
      Queue_ID        : out Ada.Strings.Unbounded.Unbounded_String;
      Status          : out Publication_Status);

   --  Fenced upgrade-only publication.  It preserves v1 retry/due state and
   --  maps ambiguous historical terminal controls to quarantine.  Ordinary
   --  producers cannot select these lifecycle targets.
   procedure Publish_Imported_Canonical
     (Queue           : in out Queue_Handle;
      Kind            : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      Principal_UID   : String;
      Data            : Dasyure_JSON.Value;
      Logical_ID      : String;
      Due_Us          : Dasyure_Spool_Helpers.V2_Timestamp;
      Retry_Count     : Natural;
      Terminal        : Boolean;
      Verified_Key_ID : String;
      Queue_ID        : out Ada.Strings.Unbounded.Unbounded_String;
      Status          : out Publication_Status);

   --  Claim from one folder.  One folder, one worker: the folder named
   --  here is the only one this call reads.
   procedure Claim_Next
     (Queue  : in out Queue_Handle;
      Stage  : Dasyure_Spool_Helpers.V2_Worker_Folder;
      Now_Us : Dasyure_Spool_Helpers.V2_Timestamp;
      Status : out Business_Claim_Status;
      Job    : out Claimed_Job);

   --  Work succeeded: move the payload to the folder that records the
   --  outcome -- sent, delivered, or terminal for internal work.  It is
   --  not deleted here; the folder's own thread does that.
   procedure Finish
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Status : out Completion_Status);

   function Is_Claimed (Job : Claimed_Job) return Boolean;

   --  The job this task took has ended (worked, moved or given back): what
   --  it publishes from now on is not that job's child, and a batch it
   --  left open is settled.
   procedure Clear_Current_Job;

   --  The oldest message of a memory state (ingress, validation, ready,
   --  local), waiting up to Wait: No_Eligible_Job when none came.  The
   --  queue handle is the message's partition's.  One that does not
   --  decode stops in terminal, as a claim does.
   procedure Take_Next
     (Stage  : Dasyure_Spool_Helpers.V2_Worker_Folder;
      Wait   : Duration;
      Queue  : out Queue_Handle;
      Job    : out Claimed_Job;
      Status : out Business_Claim_Status);

   --  No queue and no job: the defaults of a caller that has none.
   No_Queue : constant Queue_Handle;
   No_Job   : constant Claimed_Job;

   --  The partition a queue handle is on.
   function Partition_Name (Queue : Queue_Handle) return String;

   --  A job not finished and not moved goes back where it was taken
   --  from: into its memory state's queue, or nowhere for a folder's.
   procedure Abandon (Queue : Queue_Handle; Job : in out Claimed_Job);

   --  A local delivery whose timeline is not ready yet waits in stalled
   --  until Due_Us, its attempts not counted: the timeline is moving
   --  from its earlier store, not failing.
   procedure Hold_Local
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Due_Us : Dasyure_Spool_Helpers.V2_Timestamp;
      Status : out Completion_Status);
   function Queue_ID (Job : Claimed_Job) return String;
   function Envelope
     (Job : Claimed_Job)
      return Dasyure_Spool_Envelope.V2.Decoded_Envelope;

   --  A delivery still sitting in ready or waiting has not reached its
   --  door yet: it was scheduled for later and its hour has now come,
   --  or an older version put it there.  One whose hour was already
   --  past at sanitization went straight to its door and pays nothing.
   function Needs_Dispatch (Job : Claimed_Job) return Boolean;

   --  Move it there.  The control is not worked in this step -- the
   --  stage that reads that door takes it on the next pass, which is
   --  also what happens by itself after a crash in between.
   procedure Dispatch
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Status : out Completion_Status);

   procedure Acknowledge
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Status : out Completion_Status);

   --  Only the transport outcome may change during an output retry; the
   --  signed Activity and all delivery identities remain canonical.
   type Output_Retry_Status is record
      Known : Boolean := False;
      Code  : Natural := 0;
   end record;

   procedure Defer
     (Queue           : in out Queue_Handle;
      Job             : in out Claimed_Job;
      Next_Due_Us     : Dasyure_Spool_Helpers.V2_Timestamp;
      Next_Retry_Count : Natural;
      Status          : out Completion_Status;
      Output_Status   : Output_Retry_Status := (False, 0);
      --  The work could not reach another machine: it waits in deferred
      --  with the unreachable peers, not in scheduling.
      Remote          : Boolean := False;
      --  Why, kept in the envelope while it waits.
      Last_Error      : String := "");

   procedure Fail
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Now_Us : Dasyure_Spool_Helpers.V2_Timestamp;
      Status : out Completion_Status);

   --  An audience control that waited three days at its door, whatever
   --  it carries: best effort has an end, in terminal (doc/audience.md).
   procedure Expire
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Now_Us : Dasyure_Spool_Helpers.V2_Timestamp;
      Status : out Completion_Status);

   procedure Exhaust
     (Queue      : in out Queue_Handle;
      Job        : in out Claimed_Job;
      Now_Us     : Dasyure_Spool_Helpers.V2_Timestamp;
      Status     : out Completion_Status;
      --  Why it was given up, kept in the envelope in terminal.
      Last_Error : String := "");

   procedure Quarantine
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Now_Us : Dasyure_Spool_Helpers.V2_Timestamp;
      Status : out Completion_Status);

private
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type Queue_Handle is record
      Partition : Dasyure_Spool_IO.V2.Partition_Handle;
      Scope     : Dasyure_Spool_Envelope_Helpers.Queue_Scope :=
        Dasyure_Spool_Envelope_Helpers.Unknown_Scope;
      User_ID   : Text;
      Ready     : Boolean := False;
   end record;

   type Claimed_Job is record
      Raw     : Dasyure_Spool_IO.V2.Physical_Job;
      Decoded : Dasyure_Spool_Envelope.V2.Decoded_Envelope;
      Valid   : Boolean := False;
   end record;
   No_Queue : constant Queue_Handle := (others => <>);
   No_Job   : constant Claimed_Job := (Raw => <>, Decoded => <>, Valid => False);
end Dasyure_Durable_Spool.V2;
