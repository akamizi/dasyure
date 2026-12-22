package Dasyure_Spool_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Current_Schema_Version : constant Positive := 1;
   Job_ID_Length          : constant Positive := 32;
   Partition_Key_Max      : constant Positive := 128;
   Decimal_Field_Width    : constant Positive := 19;
   Retry_Field_Width      : constant Positive := 10;
   Control_Name_Length    : constant Positive := 88;
   Max_Retry_Count        : constant Natural := 999_999_999;

   --  Schema 2 is deliberately additive until the isolated spool-v2 layout is
   --  activated.  The unqualified declarations above remain the deployed v1
   --  contract during the migration phases.
   V2_Schema_Version       : constant Positive := 2;
   V2_Queue_ID_Length      : constant Positive := 20;
   V2_Timestamp_Width      : constant Positive := 16;
   V2_Sequence_Width       : constant Positive := 3;
   V2_Queue_File_Length    : constant Positive := 25;
   V2_User_UID_Max_Bytes   : constant Positive := 128;
   V2_User_Partition_Max   : constant Positive := 209;
   V2_Local_Partition_Max  : constant Positive := 213;
   V2_Sequence_Max         : constant Natural := 16#FFF#;
   V2_Timestamp_Max        : constant Long_Long_Integer :=
     9_999_999_999_999_999;

   subtype V2_Timestamp is
     Long_Long_Integer range 0 .. V2_Timestamp_Max;
   subtype V2_Sequence is Natural range 0 .. V2_Sequence_Max;
   subtype V2_Queue_ID_String is String (1 .. V2_Queue_ID_Length);

   --  Untrusted S2S input enters at ingress, is sanitized, then waits in
   --  validation for the sender-side checks (instance blocks, probes, ...)
   --  before moving to ready.  No stage has a claim directory: a control
   --  is worked where it lies and moves only once the step is done, so a
   --  crash simply repeats that step.  While a stage holds a control the
   --  scheduler keeps its id, which is what stops a second worker from
   --  taking it, on disk or after a recovery.
   type V2_Spool_State is
     (V2_Tmp,
      --  The sender is being slowed down by this instance.  A state and
      --  not a number of seconds added at publication: a state machine
      --  has states, and a payload held back must be visible in the
      --  folder that says why, not mixed with feed polls due at dawn.
      V2_Tarpit,
      --  The sender has a maximum: at most so many of its messages go on
      --  per window, oldest first, and the others wait here for their
      --  turn.  Nothing is thrown away for waiting.  Timed, because a
      --  payload whose turn has not come is given the hour it may ask
      --  again.
      V2_Rate,
      V2_Ingress,
      V2_Validation,
      V2_Ready,
      --  Its hour has not come: a post somebody dated ahead, a feed poll
      --  due at dawn, a payload whose work failed and will be tried
      --  again.  The folder watches a clock and nothing else, so the job
      --  that reads it is a scheduler and the folder carries its name.
      V2_Scheduling,
      --  The two doors out, one per kind of delivery, as an SMTP spool
      --  keeps one queue per transport.  A control here is claimed by
      --  being here: moving it in is the taking, which is atomic, so
      --  two workers cannot both be sending it.
      --
      --  The door to other servers is eight lanes, each a folder with
      --  its own thread.  A control's lane is a hash of its
      --  destination's host, chosen by the move that puts it at the
      --  door and never changed, so one server is always in one lane:
      --  its deliveries still go one at a time and in order, and eight
      --  servers are served at once.
      V2_Egress_0, V2_Egress_1, V2_Egress_2, V2_Egress_3,
      V2_Egress_4, V2_Egress_5, V2_Egress_6, V2_Egress_7,
      V2_Local,
      --  Best effort: a public post's copy to a server we know and that
      --  answers us, where nobody follows or is followed (doc/audience.md).
      --  Four doors of their own, beside the lanes and never in them:
      --  each copy is tried once, no room, no retry.
      V2_Audience_0, V2_Audience_1, V2_Audience_2, V2_Audience_3,
      --  A delivery outward that did not get through, waiting to be
      --  tried again.  Not the same as waiting: that is a penalty this
      --  server chose to apply on the way in, this is a fault on the
      --  way out.  One waiting room per lane, and a control waits in
      --  its own lane's.
      V2_Deferred_0, V2_Deferred_1, V2_Deferred_2, V2_Deferred_3,
      V2_Deferred_4, V2_Deferred_5, V2_Deferred_6, V2_Deferred_7,
      --  The same idea for a delivery to a reader here, and a separate
      --  queue rather than the same one.  Writing into a user's own
      --  folders depends on the storage, and on a shared filesystem
      --  the storage is a remote machine that can stop answering --
      --  the same shape as a peer that is down, with a different
      --  cause, a different cadence, and a different thing to fix.
      --
      --  Kept apart so that it is legible: with NFS unavailable, every
      --  local delivery piles up in one directory and says so, instead
      --  of mixing with peers that are merely slow.
      V2_Stalled,
      --  The three final states.  A payload here does not move again,
      --  and its own job deletes it once it is old enough -- which is
      --  the only place in the program where a payload stops existing.
      --
      --  Success used to be an unlink at the door, so the spool could
      --  say what had failed in the last week and not what had been
      --  delivered.  Two folders buy that back for the price of an
      --  entry each.
      V2_Sent,
      V2_Delivered,
      --  Everything that stopped for any other reason, good or bad.  A
      --  payload judged invalid comes here rather than being deleted:
      --  "not valid" is an opinion, and an opinion must not be able to
      --  destroy a payload.
      V2_Terminal);

   --  The type splits in two, and the split is the table's own: the
   --  folders whose job moves payloads on, and three whose job deletes
   --  them.  There is no third kind, and the declaration order above
   --  puts each half in one range.
   --
   --  tmp is in the first half.  It is a folder, it has a job, and that
   --  job decides where each payload goes -- which is what a state is.
   --  It used to be carved out of every question by hand, four times,
   --  and calling it something other than a state was the reason.
   subtype V2_Worker_Folder is V2_Spool_State range V2_Tmp .. V2_Stalled;

   --  Where a payload stops.  Nothing leaves these three; their own job
   --  deletes them, and they are the only three folders whose job may
   --  delete anything at all.
   subtype V2_Final_State is V2_Spool_State range V2_Sent .. V2_Terminal;

   --  The lanes of the door to other servers: lane k is the pair
   --  egress-k, deferred-k.
   V2_Lane_Count : constant := 8;
   type V2_Lane is range 0 .. V2_Lane_Count - 1;

   subtype V2_Egress_State is
     V2_Spool_State range V2_Egress_0 .. V2_Egress_7;
   subtype V2_Deferred_State is
     V2_Spool_State range V2_Deferred_0 .. V2_Deferred_7;

   function V2_Egress_Of (Lane : V2_Lane) return V2_Egress_State
   is
     (case Lane is
        when 0 => V2_Egress_0, when 1 => V2_Egress_1,
        when 2 => V2_Egress_2, when 3 => V2_Egress_3,
        when 4 => V2_Egress_4, when 5 => V2_Egress_5,
        when 6 => V2_Egress_6, when 7 => V2_Egress_7)
     with Global => null;

   --  Audience's four doors: lanes 2k and 2k+1 share door k, so a server
   --  always goes through the same one.
   subtype V2_Audience_State is
     V2_Spool_State range V2_Audience_0 .. V2_Audience_3;

   function V2_Audience_Of (Lane : V2_Lane) return V2_Audience_State
   is
     (case Lane is
        when 0 | 1 => V2_Audience_0, when 2 | 3 => V2_Audience_1,
        when 4 | 5 => V2_Audience_2, when 6 | 7 => V2_Audience_3)
     with Global => null;

   function V2_Deferred_Of (Lane : V2_Lane) return V2_Deferred_State
   is
     (case Lane is
        when 0 => V2_Deferred_0, when 1 => V2_Deferred_1,
        when 2 => V2_Deferred_2, when 3 => V2_Deferred_3,
        when 4 => V2_Deferred_4, when 5 => V2_Deferred_5,
        when 6 => V2_Deferred_6, when 7 => V2_Deferred_7)
     with Global => null;

   --  The lane a folder belongs to; an audience door answers the first
   --  of its two lanes, so its door is the one V2_Audience_Of gives back;
   --  any other folder outside the lanes answers 0, which nothing in the
   --  table reads.
   function V2_Lane_Of (State : V2_Spool_State) return V2_Lane
   is
     (case State is
        when V2_Egress_1 | V2_Deferred_1 => 1,
        when V2_Egress_2 | V2_Deferred_2 => 2,
        when V2_Egress_3 | V2_Deferred_3 => 3,
        when V2_Egress_4 | V2_Deferred_4 => 4,
        when V2_Egress_5 | V2_Deferred_5 => 5,
        when V2_Egress_6 | V2_Deferred_6 => 6,
        when V2_Egress_7 | V2_Deferred_7 => 7,
        when V2_Audience_1               => 2,
        when V2_Audience_2               => 4,
        when V2_Audience_3               => 6,
        when others                      => 0)
     with Global => null;

   --  The lane of a destination: FNV-1a of its host, letters folded to
   --  lower case, modulo eight.  The caller hands the host without
   --  scheme, port or trailing dot; the case is folded here, so a host
   --  written in capitals is the same server and the same lane.
   function V2_Lane_Of_Host (Host : String) return V2_Lane
     with Global => null;

   --  A folder that holds a payload until an hour written in the
   --  payload arrives.  Its job has one condition and one move.
   function V2_Is_Timed (State : V2_Spool_State) return Boolean
   is
     (State in V2_Tarpit | V2_Rate | V2_Scheduling | V2_Deferred_State
               | V2_Stalled)
     with Global => null;

   type V2_Transition_Reason is
     (V2_Publish_Untrusted,
      V2_Publish_Trusted_Ready,
      V2_Publish_Trusted_Scheduled,
      V2_Import_Legacy_Deferred,
      V2_Import_Legacy_Quarantine,
      V2_Sanitize_Validation,
      V2_Validate_Passed,
      V2_Validate_Scheduled,
      V2_Validate_Invalid,
      V2_Work_Transient,
      V2_Work_Permanent,
      V2_Work_Exhausted,
      V2_Work_Invalid,
      --  Routing: the kind of job says whether a control is for
      --  somewhere else or for a reader here, and so which door it
      --  leaves by.  It is in the envelope from the moment the control
      --  is published, so this records nothing new -- it only puts the
      --  control where the answer can be read off the directory.
      V2_Dispatch_Remote,
      V2_Dispatch_Local,
      --  A copy for audience goes to its own door, outside the lanes.
      V2_Dispatch_Audience,
      --  A delivery that did not get through, but might next time --
      --  one reason per door, because they wait in different places.
      --  A delivery to another server waits in its lane's room, and
      --  that room's own thread moves it back to the lane's door when
      --  its hour comes (Deferred_Due).
      V2_Delivery_Transient,
      V2_Local_Storage_Unavailable,
      --  Work that is not a delivery but talks to another machine --
      --  fetching an announced post, an actor, an outbox -- and could
      --  not reach it.  It waits among the unreachable peers like a
      --  delivery does, and when its hour comes it goes back to ready,
      --  not to egress: it is work to do here, not a message to send.
      --  It waits in the lane of the machine it could not reach.
      V2_Remote_Work_Transient,
      V2_Deferred_Work_Due,
      --  Controls found in a layout an earlier release used are not in
      --  the machine at all: recovery puts them in, which is an entry
      --  and not a move.  They come from tmp like everything else that
      --  enters, so the one-way-in lemma covers them too -- before
      --  these existed the sweep renamed straight into a state and the
      --  proof could not see it happening.
      V2_Recover_To_Ingress,
      V2_Recover_To_Validation,
      V2_Recover_To_Ready,
      V2_Recover_To_Scheduling,
      V2_Startup_Invalid,
      --  The sender is held back.  validation sends a cleaned payload
      --  here instead of to ready, and the tarpit's own job sends it
      --  back to validation when the hour comes, which asks again.
      --  Tarpit_Elapsed is the older road, for a payload held raw
      --  before it was cleaned: it goes to ingress.
      V2_Validate_Tarpit,
      V2_Tarpit_Revalidate,
      V2_Tarpit_Elapsed,
      --  The sender has a maximum.  validation queues the payload in
      --  rate as it arrives; rate counts it when the window has room and
      --  lets it go -- to ready, or to tarpit when it has a latency
      --  still to wait out, Rate_Counted -- gives it a later hour when
      --  the window has none, and stops it in terminal when it has
      --  waited past its expiry or the maximum has become 0.
      V2_Validate_Rate,
      V2_Rate_Released,
      V2_Rate_Wait,
      V2_Rate_Refused,
      V2_Rate_Counted,
      --  The four timed folders each have one promotion, and it is the
      --  whole of what their job does: the clock, and nothing else.
      V2_Schedule_Due,
      V2_Deferred_Due,
      V2_Stalled_Due,
      --  Success.  The payload is not unlinked at the door any more; it
      --  moves to the folder that records what happened to it, and that
      --  folder's job deletes it by age.
      V2_Delivery_Sent,
      V2_Delivery_Delivered,
      --  The lane the destination names has no place left: the control
      --  waits in that lane's room, due now, and the room's thread takes
      --  it to the door when the lane has room.  Not a retry: nothing
      --  was tried, so nothing counts it.
      V2_Lane_Full,
      --  A copy that waited three days at audience's door stops there,
      --  whatever it carries: best effort has an end.
      V2_Audience_Expired,
      --  Not a payload, or not one any more.  Every folder can produce
      --  this and it always leads to terminal, because a payload is
      --  never deleted on a judgement -- only after it has reached the
      --  state that says why it stopped.
      V2_Invalid);

   type V2_Queue_ID_Metadata is record
      Valid        : Boolean;
      Timestamp_Us : V2_Timestamp;
      Sequence     : V2_Sequence;
   end record;

   Invalid_V2_Queue_ID_Metadata : constant V2_Queue_ID_Metadata :=
     (Valid => False, Timestamp_Us => 0, Sequence => 0);

   type V2_Reservation is record
      Valid            : Boolean;
      Timestamp_Us     : V2_Timestamp;
      Sequence         : V2_Sequence;
      Logical_Advance  : Boolean;
   end record;

   Invalid_V2_Reservation : constant V2_Reservation :=
     (Valid           => False,
      Timestamp_Us    => 0,
      Sequence        => 0,
      Logical_Advance => False);

   type V2_Logical_Domain is
     (V2_Input,
      V2_Input_Raw,
      V2_Input_Child,
      V2_Message_Child,
      V2_Scheduled_Logical,
      V2_Instance_Probe,
      V2_Legacy_Import);

   type V2_Partition_Kind is
     (V2_Invalid_Partition,
      V2_Global_Work_Partition,
      V2_User_Work_Partition,
      V2_Local_Federated_Partition,
      V2_Local_Home_Partition,
      V2_Local_Notifications_Partition,
      V2_Local_Groups_Partition,
      V2_Local_Authored_Partition);

   type V2_Local_Timeline is
     (V2_Local_Federated,
      V2_Local_Home,
      V2_Local_Notifications,
      V2_Local_Groups,
      V2_Local_Authored);

   --  In_Flight: a publication of this process holds the identity and
   --  its journal line is not yet durable (doc/spool-memory.md, "Into
   --  tmp"): a second one is told to try again, not that it is there.
   type V2_Logical_Presence is
     (V2_Logical_Absent,
      V2_Logical_Live,
      V2_Logical_Acquired_Quarantine,
      V2_Logical_In_Flight);

   type V2_Logical_Decision is
     (V2_No_Logical_Identity,
      V2_Logical_Available,
      V2_Already_Present,
      V2_Previously_Quarantined,
      V2_Invalid_Logical_Identity,
      V2_Publication_In_Flight);

   subtype Spool_Number is Long_Long_Integer range 0 .. Long_Long_Integer'Last;
   subtype Retry_Number is Natural range 0 .. Max_Retry_Count;

   type Control_Metadata is record
      Valid         : Boolean;
      Due_Seconds   : Spool_Number;
      Enqueue_Order : Spool_Number;
      Retry_Count   : Retry_Number;
   end record;

   Invalid_Control_Metadata : constant Control_Metadata :=
     (Valid         => False,
      Due_Seconds   => 0,
      Enqueue_Order => 0,
      Retry_Count   => 0);

   type Order_Reservation is record
      Valid : Boolean;
      Value : Spool_Number;
   end record;

   Invalid_Order_Reservation : constant Order_Reservation :=
     (Valid => False, Value => 0);

   type Job_Result is
     (Job_Succeeded,
      Transient_Error,
      Permanent_Error,
      Invalid_Job);

   type Completion_Disposition is
     (Acknowledge,
      Defer_For_Retry,
      --  The quick retries are spent but the failure was another
      --  machine's: wait for it in deferred, slowly, a bounded number
      --  of times more.
      Defer_For_Remote,
      Quarantine_Permanent,
      Quarantine_Invalid,
      Quarantine_Exhausted);

   type Completion_Decision is record
      Disposition : Completion_Disposition;
      Retry_Count : Natural;
   end record;

   function Valid_Partition_Key (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Valid_Partition_Key'Result =
           (Value'Length in 1 .. Partition_Key_Max);

   function Valid_Job_ID (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Valid_Job_ID'Result =
           (Value'Length = Job_ID_Length
            and then
              (for all Ch of Value =>
                 Ch in '0' .. '9' or else Ch in 'a' .. 'f'));

   function Control_Name
     (Due_Seconds   : Spool_Number;
      Enqueue_Order : Spool_Number;
      Retry_Count   : Retry_Number;
      Job_ID        : String) return String
     with
       Global => null,
       Pre => Valid_Job_ID (Job_ID),
       Post => Control_Name'Result'Length = Control_Name_Length;

   function Parse_Control_Name (Name : String) return Control_Metadata
     with
       Global => null,
       Post =>
         (if Parse_Control_Name'Result.Valid then
            Name'Length = Control_Name_Length);

   function Job_ID_From_Control_Name (Name : String) return String
     with
       Global => null,
       Pre => Parse_Control_Name (Name).Valid,
       Post => Job_ID_From_Control_Name'Result'Length = Job_ID_Length;

   --  How many slow retries a job waiting on another machine gets once
   --  its quick ones are spent: one every four hours for three days.
   Remote_Retry_Extra : constant Natural := 18;

   function Within_Remote_Retries
     (Retry_Count : Natural;
      Retry_Max   : Natural) return Boolean
   is
     (Retry_Count >= Retry_Max
      and then Retry_Count - Retry_Max < Remote_Retry_Extra
      and then Retry_Count < Natural'Last)
     with Global => null;

   function Decide_Completion
     (Result      : Job_Result;
      Retry_Count : Natural;
      Retry_Max   : Natural;
      Remote      : Boolean := False) return Completion_Decision
     with
       Global => null,
       Post =>
         (case Result is
            when Job_Succeeded =>
              Decide_Completion'Result =
                (Disposition => Acknowledge,
                 Retry_Count => Retry_Count),
            when Permanent_Error =>
              Decide_Completion'Result =
                (Disposition => Quarantine_Permanent,
                 Retry_Count => Retry_Count),
            when Invalid_Job =>
              Decide_Completion'Result =
                (Disposition => Quarantine_Invalid,
                 Retry_Count => Retry_Count),
            when Transient_Error =>
              (if Retry_Count < Retry_Max then
                 Decide_Completion'Result =
                   (Disposition => Defer_For_Retry,
                    Retry_Count => Retry_Count + 1)
               elsif Remote
                 and then Within_Remote_Retries (Retry_Count, Retry_Max)
               then
                 Decide_Completion'Result =
                   (Disposition => Defer_For_Remote,
                    Retry_Count => Retry_Count + 1)
               else
                 Decide_Completion'Result =
                   (Disposition => Quarantine_Exhausted,
                    Retry_Count => Retry_Count)));

   --  Retrying cannot go on for ever.  Every deferral counts one more
   --  attempt, and once the count has caught the ceiling the only
   --  answer left is to stop -- so the waiting-to-waiting turn a
   --  transient failure makes is taken a bounded number of times and
   --  then not again.
   --
   --  This is what the reachability lemma above deliberately does not
   --  say.  That one promises an exit exists from anywhere; this one
   --  is why the exit is eventually taken, and it lives here rather
   --  than in the table because it is about a number in the envelope,
   --  not about the shape of the machine.
   procedure Lemma_Retrying_Is_Finite
     with
       Ghost,
       Global => null,
       Post =>
         (for all Count in Natural =>
            (for all Max in Natural =>
               (for all Remote in Boolean =>
                  (if Decide_Completion
                        (Transient_Error, Count, Max, Remote).Disposition
                      in Defer_For_Retry | Defer_For_Remote
                   then
                     (Count < Max
                      or else (Remote
                               and then Within_Remote_Retries (Count, Max)))
                     and then
                       Decide_Completion
                         (Transient_Error, Count, Max, Remote).Retry_Count
                         = Count + 1))));


   function Earlier_Job
     (Left_Order  : Long_Long_Integer;
      Left_ID     : String;
      Right_Order : Long_Long_Integer;
      Right_ID    : String) return Boolean
     with
       Global => null,
       Pre => Left_Order >= 0 and then Right_Order >= 0,
       Post =>
         Earlier_Job'Result =
           (Left_Order < Right_Order
            or else
              (Left_Order = Right_Order and then Left_ID < Right_ID));

   function Next_Enqueue_Order
     (Observed_Order : Spool_Number;
      Clock_Order    : Spool_Number;
      Previous_Order : Spool_Number) return Order_Reservation
     with
       Global => null,
       Post =>
         (if Observed_Order = Spool_Number'Last
              or else Clock_Order = Spool_Number'Last
              or else Previous_Order = Spool_Number'Last
          then Next_Enqueue_Order'Result = Invalid_Order_Reservation
          else Next_Enqueue_Order'Result.Valid
            and then Next_Enqueue_Order'Result.Value > Observed_Order
            and then Next_Enqueue_Order'Result.Value > Clock_Order
            and then Next_Enqueue_Order'Result.Value > Previous_Order);

   function Legacy_Due_Seconds (Ntid : String) return Control_Metadata
     with
       Global => null,
       Post =>
         (if Legacy_Due_Seconds'Result.Valid then
            Legacy_Due_Seconds'Result.Enqueue_Order = 0
            and then Legacy_Due_Seconds'Result.Retry_Count = 0);

   function Valid_V2_Queue_ID (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Valid_V2_Queue_ID'Result =
           (Value'Length = V2_Queue_ID_Length
            and then
              (for all Index in
                 Value'First .. Value'First + V2_Timestamp_Width - 1 =>
                   Value (Index) in '0' .. '9')
            and then Value (Value'First + V2_Timestamp_Width) = '-'
            and then
              (for all Index in
                 Value'First + V2_Timestamp_Width + 1 .. Value'Last =>
                   Value (Index) in '0' .. '9' | 'A' .. 'F'));

   function V2_Timestamp_Value (Value : String) return V2_Timestamp
     with Global => null, Pre => Valid_V2_Queue_ID (Value),
       Post => V2_Timestamp_Value'Result =
           Long_Long_Integer
             (Character'Pos (Value (Value'First + 0)) - Character'Pos ('0')) * 10 ** 15
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 1)) - Character'Pos ('0')) * 10 ** 14
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 2)) - Character'Pos ('0')) * 10 ** 13
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 3)) - Character'Pos ('0')) * 10 ** 12
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 4)) - Character'Pos ('0')) * 10 ** 11
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 5)) - Character'Pos ('0')) * 10 ** 10
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 6)) - Character'Pos ('0')) * 10 ** 9
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 7)) - Character'Pos ('0')) * 10 ** 8
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 8)) - Character'Pos ('0')) * 10 ** 7
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 9)) - Character'Pos ('0')) * 10 ** 6
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 10)) - Character'Pos ('0')) * 10 ** 5
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 11)) - Character'Pos ('0')) * 10 ** 4
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 12)) - Character'Pos ('0')) * 10 ** 3
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 13)) - Character'Pos ('0')) * 10 ** 2
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 14)) - Character'Pos ('0')) * 10 ** 1
         + Long_Long_Integer
             (Character'Pos (Value (Value'First + 15)) - Character'Pos ('0'));

   function V2_Sequence_Value (Value : String) return V2_Sequence
     with Global => null, Pre => Valid_V2_Queue_ID (Value),
       Post => V2_Sequence_Value'Result =
         (if Value (Value'First + 17) in '0' .. '9'
            then Character'Pos (Value (Value'First + 17)) - Character'Pos ('0')
            else Character'Pos (Value (Value'First + 17)) - Character'Pos ('A') + 10) * 256
         + (if Value (Value'First + 18) in '0' .. '9'
            then Character'Pos (Value (Value'First + 18)) - Character'Pos ('0')
            else Character'Pos (Value (Value'First + 18)) - Character'Pos ('A') + 10) * 16
         + (if Value (Value'First + 19) in '0' .. '9'
            then Character'Pos (Value (Value'First + 19)) - Character'Pos ('0')
            else Character'Pos (Value (Value'First + 19)) - Character'Pos ('A') + 10);

   function Parse_V2_Queue_ID (Value : String) return V2_Queue_ID_Metadata
     with Global => null,
       Post => Parse_V2_Queue_ID'Result =
         (if not Valid_V2_Queue_ID (Value) then Invalid_V2_Queue_ID_Metadata
          else V2_Queue_ID_Metadata'
            (Valid => True,
             Timestamp_Us => V2_Timestamp_Value (Value),
             Sequence => V2_Sequence_Value (Value)));

   function V2_Queue_ID
     (Timestamp_Us : V2_Timestamp;
      Sequence     : V2_Sequence) return V2_Queue_ID_String
     with
       Global => null,
       Post =>
         V2_Queue_ID'Result (17) = '-'
         and then
           (for all Index in 1 .. 16 =>
              V2_Queue_ID'Result (Index) in '0' .. '9')
         and then
           (for all Index in 18 .. 20 =>
              V2_Queue_ID'Result (Index) in '0' .. '9' | 'A' .. 'F')
         and then
           Parse_V2_Queue_ID (V2_Queue_ID'Result) =
             V2_Queue_ID_Metadata'
               (Valid        => True,
                Timestamp_Us => Timestamp_Us,
                Sequence     => Sequence);

   function Reserve_V2_Queue_ID
     (Now_Us            : V2_Timestamp;
      Last_Us           : V2_Timestamp;
      Previous_Sequence : V2_Sequence) return V2_Reservation
     with
       Global => null,
       Post =>
         (if Reserve_V2_Queue_ID'Result.Valid then
            Reserve_V2_Queue_ID'Result.Timestamp_Us >= Last_Us
            and then
              (Reserve_V2_Queue_ID'Result.Timestamp_Us > Last_Us
               or else
                 Reserve_V2_Queue_ID'Result.Sequence > Previous_Sequence));

   function V2_ID_Is_Later
     (Left  : V2_Queue_ID_Metadata;
      Right : V2_Queue_ID_Metadata) return Boolean
     with
       Global => null,
       Post =>
         V2_ID_Is_Later'Result =
           (Left.Valid
            and then
              (not Right.Valid
               or else Left.Timestamp_Us > Right.Timestamp_Us
               or else
                 (Left.Timestamp_Us = Right.Timestamp_Us
                  and then Left.Sequence > Right.Sequence)));

   function V2_Shard
     (Timestamp_Us : V2_Timestamp;
      Sequence     : V2_Sequence) return Character
     with
       Global => null,
       Post => V2_Shard'Result in '0' .. '9' | 'A' .. 'F';

   --  The spool layout, in one place.  A state's directory name and the
   --  shape of that directory are given here and nowhere else: changing
   --  this table changes the layout, and the code that creates, scans and
   --  walks the spool follows without being touched.
   --
   --  Flat:            <state>/<shard>/<control>
   --  Minute_Bucketed: <state>/<YYYYMMDDThhmmZ>/<shard>/<control>
   --  Month_Bucketed:  <state>/<YYYYMM>/<shard>/<control>
   type V2_State_Shape is
     (V2_Flat, V2_Minute_Bucketed, V2_Month_Bucketed);

   V2_State_Name_Max : constant := 16;

   type V2_State_Layout is record
      Name   : String (1 .. V2_State_Name_Max);
      Length : Positive;
      Shape  : V2_State_Shape;
   end record;

   V2_Layout : constant array (V2_Spool_State) of V2_State_Layout :=
     [V2_Tmp        => ("tmp             ",  3, V2_Flat),
      V2_Tarpit     => ("tarpit          ",  6, V2_Minute_Bucketed),
      V2_Rate       => ("rate            ",  4, V2_Minute_Bucketed),
      V2_Ingress    => ("ingress         ",  7, V2_Flat),
      V2_Validation => ("validation      ", 10, V2_Flat),
      V2_Ready      => ("ready           ",  5, V2_Flat),
      V2_Scheduling => ("scheduling      ", 10, V2_Minute_Bucketed),
      V2_Egress_0   => ("egress-0        ",  8, V2_Flat),
      V2_Egress_1   => ("egress-1        ",  8, V2_Flat),
      V2_Egress_2   => ("egress-2        ",  8, V2_Flat),
      V2_Egress_3   => ("egress-3        ",  8, V2_Flat),
      V2_Egress_4   => ("egress-4        ",  8, V2_Flat),
      V2_Egress_5   => ("egress-5        ",  8, V2_Flat),
      V2_Egress_6   => ("egress-6        ",  8, V2_Flat),
      V2_Egress_7   => ("egress-7        ",  8, V2_Flat),
      V2_Local      => ("local           ",  5, V2_Flat),
      V2_Audience_0 => ("audience-0      ", 10, V2_Flat),
      V2_Audience_1 => ("audience-1      ", 10, V2_Flat),
      V2_Audience_2 => ("audience-2      ", 10, V2_Flat),
      V2_Audience_3 => ("audience-3      ", 10, V2_Flat),
      --  Bucketed by the minute it is next due, like scheduling: all
      --  the timed folders are swept by the clock, and a flat
      --  directory of everything owed would be read in full every pass.
      V2_Deferred_0 => ("deferred-0      ", 10, V2_Minute_Bucketed),
      V2_Deferred_1 => ("deferred-1      ", 10, V2_Minute_Bucketed),
      V2_Deferred_2 => ("deferred-2      ", 10, V2_Minute_Bucketed),
      V2_Deferred_3 => ("deferred-3      ", 10, V2_Minute_Bucketed),
      V2_Deferred_4 => ("deferred-4      ", 10, V2_Minute_Bucketed),
      V2_Deferred_5 => ("deferred-5      ", 10, V2_Minute_Bucketed),
      V2_Deferred_6 => ("deferred-6      ", 10, V2_Minute_Bucketed),
      V2_Deferred_7 => ("deferred-7      ", 10, V2_Minute_Bucketed),
      V2_Stalled    => ("stalled         ",  7, V2_Minute_Bucketed),
      --  The three final folders are swept by age, so they are bucketed
      --  by month: a sweep opens the months that can hold anything
      --  expired and leaves the current one alone.
      V2_Sent       => ("sent            ",  4, V2_Month_Bucketed),
      V2_Delivered  => ("delivered       ",  9, V2_Month_Bucketed),
      V2_Terminal   => ("terminal        ",  8, V2_Month_Bucketed)];

   function V2_State_Directory_Name (State : V2_Spool_State) return String
     with
       Global => null,
       Post =>
         V2_State_Directory_Name'Result =
           V2_Layout (State).Name (1 .. V2_Layout (State).Length);

   function V2_State_Shape_Of (State : V2_Spool_State) return V2_State_Shape
     with
       Global => null,
       Post => V2_State_Shape_Of'Result = V2_Layout (State).Shape;

   function V2_State_Uses_Generation
     (State : V2_Spool_State) return Boolean
     with
       Global => null,
       Post =>
         V2_State_Uses_Generation'Result = False;

   --  The folders whose files count against the limit on how much may
   --  wait at the door: what has come in and is not yet checked.  Not
   --  tarpit nor rate: there this instance holds a sender back on
   --  purpose, for days, and counted there the limit was reached by the
   --  held messages alone -- and from then every delivery, from anyone,
   --  was turned away.  Counting them also read every minute bucket of
   --  tarpit on each delivery, seconds on the shared disk.
   function V2_Counts_For_Admission (State : V2_Spool_State) return Boolean is
     (State in V2_Tmp | V2_Ingress | V2_Validation)
     with
       Global => null,
       Post =>
         (if State in V2_Tarpit | V2_Rate
          then not V2_Counts_For_Admission'Result);

   function V2_State_Uses_Minute_Bucket
     (State : V2_Spool_State) return Boolean
     with
       Global => null,
       Post =>
         V2_State_Uses_Minute_Bucket'Result =
           (V2_Layout (State).Shape = V2_Minute_Bucketed);

   function V2_State_Uses_Month_Bucket
     (State : V2_Spool_State) return Boolean
     with
       Global => null,
       Post =>
         V2_State_Uses_Month_Bucket'Result =
           (V2_Layout (State).Shape = V2_Month_Bucketed);

   function V2_Legal_Move
     (From_State : V2_Spool_State;
      To_State   : V2_Spool_State) return Boolean
     with Global => null;

   --  Where a control goes, given why it is moving and, for the door to
   --  other servers, the lane its destination names.  A destination is
   --  not a caller's choice: every reason in the table below leads to
   --  exactly one state of one lane, so asking is the only way to find
   --  out and there is nothing to get wrong.
   --
   --  This is the half of the old predicate that was a function all
   --  along.  Kept apart from the other half because they answer
   --  different questions, and only one of them is a decision.
   function V2_Next_State
     (Reason : V2_Transition_Reason;
      Lane   : V2_Lane) return V2_Spool_State
     with Global => null;

   --  The reasons whose destination the lane chooses: a lane's folder,
   --  or the audience door of that lane.  Asking for one of them without
   --  the lane would put the control in lane 0 whatever its destination,
   --  so the short form refuses them.
   function V2_Picks_Lane (Reason : V2_Transition_Reason) return Boolean
   is
     (Reason in V2_Dispatch_Remote | V2_Deferred_Due
                | V2_Delivery_Transient | V2_Remote_Work_Transient
                | V2_Lane_Full | V2_Dispatch_Audience)
     with Global => null;

   function V2_Next_State
     (Reason : V2_Transition_Reason) return V2_Spool_State
     with
       Global => null,
       Pre    => not V2_Picks_Lane (Reason);

   --  Whether a control in this state may leave it for that reason,
   --  towards that lane.  Some reasons accept more than one origin -- a
   --  transient failure can strike a control that was ready or one
   --  already waiting -- so this stays a question, not an answer.
   function V2_Can_Leave
     (From_State : V2_Spool_State;
      Reason     : V2_Transition_Reason;
      Lane       : V2_Lane) return Boolean
     with Global => null;

   --  The whole rule: may this control leave, and is that where it
   --  goes.  Both halves together, and nothing of its own: the lane is
   --  the one the destination folder names.
   function V2_Transition_Allowed
     (From_State : V2_Spool_State;
      To_State   : V2_Spool_State;
      Reason     : V2_Transition_Reason) return Boolean
     with
       Global => null,
       Post   =>
         V2_Transition_Allowed'Result =
           (V2_Can_Leave (From_State, Reason, V2_Lane_Of (To_State))
            and then To_State = V2_Next_State (Reason, V2_Lane_Of (To_State)));

   --  What the shape of the spool guarantees, stated so that it cannot
   --  quietly stop being true.  These are proved about the table, not
   --  checked by hand: adding a state, or dropping a reason, has to
   --  keep them or the build does not pass.
   --
   --  Why the causes are not here: which reason ended a control is
   --  business, and business changes.  What must not change is that
   --  everything which comes in has somewhere to go and somewhere to
   --  stop.

   --  Everything enters through staging and nothing returns to it, so
   --  Tmp is the only way in -- whatever the thing is, RSS, a group, a
   --  signed delivery from a peer.
   procedure Lemma_Only_Tmp_Is_Initial
     with
       Ghost,
       Global => null,
       Post =>
         (for all R in V2_Transition_Reason =>
            (for all L in V2_Lane =>
               V2_Next_State (R, L) /= V2_Tmp));

   --  Terminal is where a control stops.  Nothing leaves it, so it
   --  cannot be a stage somebody later treats as one.
   procedure Lemma_Terminal_Is_Final
     with
       Ghost,
       Global => null,
       Post =>
         (for all S in V2_Final_State =>
            (for all R in V2_Transition_Reason =>
               (for all L in V2_Lane =>
                  not V2_Can_Leave (S, R, L))));

   --  How far this state is from the end, declared rather than
   --  computed.  It is the author's statement, and the lemma below is
   --  what checks the statement is consistent with the table: adding a
   --  state means giving it a number, and giving it the wrong one
   --  fails the proof.
   --
   --  Everything is one move from the end today.  That is a fact about
   --  the table as it stands, not a rule -- a state whose honest exits
   --  all go deeper in would take a larger number, and the lemma would
   --  accept it so long as one exit leads somewhere smaller.
   function V2_Steps_To_End (State : V2_Spool_State) return Natural
   is
     (case State is
        when V2_Final_State => 0,
        when others         => 1)
     with Ghost, Global => null;

   --  Nothing can be trapped: from every state that is not the end,
   --  some exit leads strictly closer to it.  A chain of naturals that
   --  strictly decreases cannot go on for ever, so a path out exists
   --  from anywhere.
   --
   --  Said with a measure rather than by following the path, for two
   --  reasons.  It needs no recursion, and so no aspect the compiler
   --  that builds the image has never heard of -- the first version
   --  used Subprogram_Variant, proved here and would not compile
   --  there.  And it is honest about being general: it does not demand
   --  a single step to the end, which was an earlier version's mistake
   --  and made a wheel with terminal at the hub.
   --
   --  Reachable, not reached: a control can go from waiting to waiting
   --  on a transient failure, and what stops that turning for ever is
   --  the retry count in the envelope -- runtime, not shape.
   procedure Lemma_Every_State_Reaches_The_End
     with
       Ghost,
       Global => null,
       Post =>
         (for all S in V2_Spool_State =>
            (if S not in V2_Final_State then
               (for some R in V2_Transition_Reason =>
                  (for some L in V2_Lane =>
                     V2_Can_Leave (S, R, L)
                     and then V2_Steps_To_End (V2_Next_State (R, L))
                                < V2_Steps_To_End (S)))));

   --  LIVENESS, the table's half of it.  From every state that is not
   --  final, a single move reaches a final one.  Not "a path exists" --
   --  one edge.  It holds because V2_Invalid leaves every folder that
   --  holds payloads and always lands in terminal, so no folder can
   --  ever be a place a payload has no way out of.
   --
   --  What this does not say is that the move is taken.  That needs the
   --  job to run, and a job is code, not a table: the part of liveness
   --  that lives outside this package is that every worker comes back
   --  round, which is why no worker may let an exception end it.
   procedure Lemma_Final_Is_One_Move_Away
     with
       Ghost,
       Global => null,
       Post =>
         (for all S in V2_Spool_State =>
            (if S not in V2_Final_State then
               (for some R in V2_Transition_Reason =>
                  (for some L in V2_Lane =>
                     V2_Can_Leave (S, R, L)
                     and then V2_Next_State (R, L) in V2_Final_State))));

   --  SAFETY, the table's half of it.  A judgement of "this is not a
   --  payload" is a transition like any other, and it lands in
   --  terminal.  There is no reason in the table whose effect is to
   --  remove a payload from the machine.
   --
   --  Deleting on a judgement would put safety at the mercy of an
   --  opinion: "not valid" can be wrong, and a wrong opinion would
   --  destroy a payload that cannot be got back.  Reaching terminal
   --  costs one directory entry for seven days and cannot lose
   --  anything.
   procedure Lemma_Invalid_Stops_And_Does_Not_Destroy
     with
       Ghost,
       Global => null,
       Post =>
         (for all L in V2_Lane =>
            V2_Next_State (V2_Invalid, L) = V2_Terminal
            and then
              (for all S in V2_Spool_State =>
                 (if S not in V2_Final_State
                  then V2_Can_Leave (S, V2_Invalid, L))));

   --  A control never changes lane.  Every move from a lane's folder
   --  that lands in a lane's folder lands in the same lane, so what is
   --  bound for one server stays behind that server's earlier
   --  deliveries, retries included, and no two lane threads can ever
   --  hold the same control.
   procedure Lemma_A_Control_Keeps_Its_Lane
     with
       Ghost,
       Global => null,
       Post =>
         (for all S in V2_Spool_State =>
            (for all R in V2_Transition_Reason =>
               (for all L in V2_Lane =>
                  (if S in V2_Egress_State | V2_Deferred_State
                     and then V2_Can_Leave (S, R, L)
                     and then V2_Next_State (R, L) in
                       V2_Egress_State | V2_Deferred_State
                   then V2_Lane_Of (V2_Next_State (R, L))
                          = V2_Lane_Of (S)))));

   --  Audience is one try (doc/audience.md): from its doors a copy goes
   --  only to sent or terminal, never to a room, a lane or back.
   procedure Lemma_Audience_Is_One_Try
     with
       Ghost,
       Global => null,
       Post =>
         (for all S in V2_Audience_State =>
            (for all R in V2_Transition_Reason =>
               (for all L in V2_Lane =>
                  (if V2_Can_Leave (S, R, L)
                   then V2_Next_State (R, L) in V2_Final_State))));

   --  A control refused a place at a lane's door waits in that lane's
   --  own room: V2_Lane_Full leads where V2_Dispatch_Remote would have
   --  led, one step aside, in the same lane.
   procedure Lemma_Lane_Full_Waits_In_Its_Lane
     with
       Ghost,
       Global => null,
       Post =>
         (for all S in V2_Spool_State =>
            (for all L in V2_Lane =>
               (if V2_Can_Leave (S, V2_Lane_Full, L)
                then V2_Can_Leave (S, V2_Dispatch_Remote, L)
                     and then V2_Next_State (V2_Lane_Full, L)
                                = V2_Deferred_Of (L)
                     and then V2_Next_State (V2_Dispatch_Remote, L)
                                = V2_Egress_Of (L))));

   --  Nothing leaves a lane's door or room for a state V2_Lane_Full
   --  leaves from, but work going back to ready: an output overflows
   --  into a room at most once on its way to the door.
   procedure Lemma_Overflow_Once
     with
       Ghost,
       Global => null,
       Post =>
         (for all S in V2_Spool_State =>
            (for all R in V2_Transition_Reason =>
               (for all L in V2_Lane =>
                  (if S in V2_Egress_State | V2_Deferred_State
                     and then V2_Can_Leave (S, R, L)
                     and then V2_Next_State (R, L) in
                       V2_Tmp | V2_Ingress | V2_Ready | V2_Scheduling
                   then R = V2_Deferred_Work_Due))));

   --  May this folder's worker delete a payload?  Three folders, and
   --  they are the only three places in the program where a payload
   --  stops existing.  Everything else moves it, invalid included.
   function V2_Can_Acknowledge (State : V2_Spool_State) return Boolean
     with
       Global => null,
       Post =>
         V2_Can_Acknowledge'Result = (State in V2_Final_State);

   --  Does the scheduler's index hold a payload in this folder?  The
   --  folders with a worker, and not the three whose worker only
   --  deletes.  Said as a range rather than a list, because a list was
   --  wrong the moment the table grew and nobody extended it.
   function V2_Is_Schedulable (State : V2_Spool_State) return Boolean
   is
     (State in V2_Worker_Folder)
     with Global => null;

   --  May this worker take this payload?  A worker reads one folder, so
   --  the folder it reads is the whole of the question; for the four
   --  timed folders the hour written in the payload must also have
   --  come.
   --
   --  This was five named stages, each mapping to a list of folders,
   --  because one worker read a folder and the folder next to it.  One
   --  folder one worker makes the mapping the identity, and the list
   --  cannot drift from the table because there is no list.
   function V2_Can_Claim
     (Folder : V2_Worker_Folder;
      State  : V2_Spool_State;
      Due_Us : V2_Timestamp;
      Now_Us : V2_Timestamp) return Boolean
   is
     (Folder = State
      and then (if V2_Is_Timed (State) then Due_Us <= Now_Us))
     with Global => null;

   procedure Lemma_Claimable_Is_Schedulable
     with
       Ghost,
       Global => null,
       Post =>
         (for all Folder in V2_Worker_Folder =>
            (for all S in V2_Spool_State =>
               (for all D in V2_Timestamp =>
                  (for all N in V2_Timestamp =>
                     (if V2_Can_Claim (Folder, S, D, N) then
                        V2_Is_Schedulable (S))))));

   function V2_Needs_Startup_Recovery
     (State : V2_Spool_State) return Boolean
     with
       Global => null,
       Post =>
         V2_Needs_Startup_Recovery'Result = False;

   function Valid_V2_Shard_Name (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Valid_V2_Shard_Name'Result =
           (Value'Length = 1
            and then Value (Value'First) in '0' .. '9' | 'A' .. 'F');

   function Valid_V2_Control_File_Name (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Valid_V2_Control_File_Name'Result =
           (Value'Length = V2_Queue_File_Length
            and then
              Value
                (Value'Last - 4 .. Value'Last) = ".json"
            and then Valid_V2_Queue_ID
              (Value (Value'First .. Value'Last - 5)));

   function V2_Queue_ID_From_File_Name (Value : String) return String
     with
       Global => null,
       Pre =>
         Value'Length = V2_Queue_File_Length
         and then Valid_V2_Control_File_Name (Value),
       Post =>
         V2_Queue_ID_From_File_Name'Result'Length = V2_Queue_ID_Length
         and then Valid_V2_Queue_ID (V2_Queue_ID_From_File_Name'Result);

   function Valid_V2_Minute_Bucket (Value : String) return Boolean
     with Global => null;

   function Valid_V2_Month_Bucket (Value : String) return Boolean
     with Global => null;

   function Valid_V2_UID_Bytes (UID : String) return Boolean
     with
       Global => null,
       Post =>
         (if Valid_V2_UID_Bytes'Result then
            UID'Length in 1 .. V2_User_UID_Max_Bytes);

   function V2_User_Partition (UID : String) return String
     with
       Global => null,
       Pre =>
         UID'Length in 1 .. V2_User_UID_Max_Bytes
         and then Valid_V2_UID_Bytes (UID),
       Post =>
         V2_User_Partition'Result'Length in 6 .. V2_User_Partition_Max;

   function Valid_V2_User_Partition (Value : String) return Boolean
     with
       Global => null,
       Post =>
         (if Valid_V2_User_Partition'Result then
            Value'Length in 6 .. V2_User_Partition_Max);

   function V2_UID_From_Partition (Value : String) return String
     with
       Global => null,
       Pre =>
         Value'Length in 6 .. V2_User_Partition_Max
         and then Valid_V2_User_Partition (Value),
       Post =>
         V2_UID_From_Partition'Result'Length in 1 .. V2_User_UID_Max_Bytes;

   function V2_Local_Partition
     (UID      : String;
      Timeline : V2_Local_Timeline) return String
     with
       Global => null,
       Pre =>
         (if Timeline = V2_Local_Federated then UID'Length = 0
          else UID'Length in 1 .. V2_User_UID_Max_Bytes
            and then Valid_V2_UID_Bytes (UID)),
       Post =>
         V2_Local_Partition'Result'Length in 7 .. V2_Local_Partition_Max
         and then
           (case Timeline is
               when V2_Local_Federated =>
                  V2_Local_Partition'Result = "p-l-g-f",
               when V2_Local_Home =>
                  V2_Local_Partition'Result
                    (V2_Local_Partition'Result'Last - 1
                     .. V2_Local_Partition'Result'Last) = "-h",
               when V2_Local_Notifications =>
                  V2_Local_Partition'Result
                    (V2_Local_Partition'Result'Last - 1
                     .. V2_Local_Partition'Result'Last) = "-n",
               when V2_Local_Groups =>
                  V2_Local_Partition'Result
                    (V2_Local_Partition'Result'Last - 1
                     .. V2_Local_Partition'Result'Last) = "-g",
               when V2_Local_Authored =>
                  V2_Local_Partition'Result
                    (V2_Local_Partition'Result'Last - 1
                     .. V2_Local_Partition'Result'Last) = "-a");

   function Parse_V2_Partition (Value : String) return V2_Partition_Kind
     with
       Global => null,
       Post =>
         (if Parse_V2_Partition'Result /= V2_Invalid_Partition then
            Value'Length in 3 .. V2_Local_Partition_Max)
         and then
           (if Parse_V2_Partition'Result = V2_User_Work_Partition then
              Valid_V2_User_Partition (Value))
         and then
           (if Parse_V2_Partition'Result in
              V2_Local_Home_Partition
                | V2_Local_Notifications_Partition
                | V2_Local_Groups_Partition
                | V2_Local_Authored_Partition
            then Value'Length in 10 .. V2_Local_Partition_Max);

   function Valid_V2_Partition (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Valid_V2_Partition'Result =
           (Parse_V2_Partition (Value) /= V2_Invalid_Partition);

   function V2_Partition_UID (Value : String) return String
     with
       Global => null,
       Pre => Valid_V2_Partition (Value),
       Post => V2_Partition_UID'Result'Length <= V2_User_UID_Max_Bytes;

   function Valid_V2_Logical_ID (Value : String) return Boolean
     with Global => null;

   function V2_Logical_Domain_Name
     (Domain : V2_Logical_Domain) return String
     with Global => null;

   function V2_Logical_Domain_Arity
     (Domain : V2_Logical_Domain) return Positive
     with Global => null;

   function V2_Logical_Inputs_Valid
     (Domain : V2_Logical_Domain;
      Count  : Natural) return Boolean
     with
       Global => null,
       Post =>
         V2_Logical_Inputs_Valid'Result =
           (Count = V2_Logical_Domain_Arity (Domain));

   function Decide_V2_Logical_Identity
     (Logical_ID : String;
      Presence   : V2_Logical_Presence) return V2_Logical_Decision
     with Global => null;
end Dasyure_Spool_Helpers;
