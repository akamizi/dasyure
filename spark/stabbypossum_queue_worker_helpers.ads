with Stabbypossum_FS_Helpers;

package Stabbypossum_Queue_Worker_Helpers
  with SPARK_Mode
is
   pragma Pure;
   use type Stabbypossum_FS_Helpers.Path_Probe_Status;

   --  An idle folder thread is woken by the step that puts work in its
   --  folder; this is only the net under a lost wake, and every look at
   --  an empty folder reads every partition's shards over NFS.
   Worker_Idle_Sleep_Seconds : constant Natural := 30;
   --  Ceiling for the configured retry count.  The delay between two
   --  attempts is the Fibonacci number of the attempt times
   --  queue_retry_minutes, so a handful of extra attempts buys days: at
   --  the default two minutes, 10 attempts span under five hours and 16
   --  span three and a half days.
   Max_Output_Retry_Count : constant Natural := 20;

   type Worker_Cycle_Action is (Continue_Work, Sleep_Idle);

   function Parent_Identity
     (Logical_ID, Physical_ID : String) return String
   with
     Global => null,
     Pre => Physical_ID'Length > 0,
     Post => Parent_Identity'Result'Length > 0
       and then Parent_Identity'Result =
         (if Logical_ID'Length > 0 then Logical_ID else Physical_ID);

   type Scheduled_Content_Action is
     (Reject_Scheduled_Content, Acknowledge_Cancelled_Content,
      Retry_Scheduled_Content, Deliver_Scheduled_Content);

   function Decide_Scheduled_Content
     (Has_Object_ID    : Boolean;
      Schedule_State  : Stabbypossum_FS_Helpers.Path_Probe_Status;
      Canonical_Read  : Boolean;
      Owned_Status    : Boolean) return Scheduled_Content_Action
   with
     Global => null,
     Post => Decide_Scheduled_Content'Result =
       (if not Has_Object_ID then Reject_Scheduled_Content
        elsif Schedule_State = Stabbypossum_FS_Helpers.Probe_Missing
        then Acknowledge_Cancelled_Content
        elsif Schedule_State = Stabbypossum_FS_Helpers.Probe_Indeterminate
          or else not Canonical_Read
        then Retry_Scheduled_Content
        elsif not Owned_Status then Reject_Scheduled_Content
        else Deliver_Scheduled_Content);

   type Output_Delivery_Result is
     (Output_Delivered,
      Output_Retryable_Failure,
      Output_Permanent_Failure);

   type Worker_Cycle_Decision is record
      Action        : Worker_Cycle_Action;
      Sleep_Seconds : Natural;
   end record;

   function Decide_Cycle (Processed_Count : Natural)
     return Worker_Cycle_Decision
     with
       Global => null,
       Post =>
         (if Processed_Count = 0 then
            Decide_Cycle'Result.Action = Sleep_Idle
            and then
              Decide_Cycle'Result.Sleep_Seconds =
                Worker_Idle_Sleep_Seconds
          else
            Decide_Cycle'Result.Action = Continue_Work
            and then Decide_Cycle'Result.Sleep_Seconds = 0);

   function Should_Sleep (Decision : Worker_Cycle_Decision) return Boolean
     with
       Global => null,
       Post => Should_Sleep'Result = (Decision.Action = Sleep_Idle);

   function Fibonacci_Retry_Multiplier
     (Retry_Count : Natural) return Natural
     with
       Global => null,
       Post =>
         (if Retry_Count = 0 then Fibonacci_Retry_Multiplier'Result = 0)
         and then
           (if Retry_Count = 1 or else Retry_Count = 2 then
              Fibonacci_Retry_Multiplier'Result = 1);

   function Retry_Delay_Seconds
     (Retries       : Natural;
      Retry_Minutes : Natural) return Natural
     with
       Global => null,
       Post =>
         (if Retries = 0 or else Retry_Minutes = 0 then
            Retry_Delay_Seconds'Result = 0);

   function Is_Queue_File_Due
     (Name        : String;
      Now_Seconds : Long_Long_Integer) return Boolean
     with Global => null;

   function Effective_Output_Retry_Max
     (Configured_Max : Natural) return Natural
     with
       Global => null,
       Post =>
         Effective_Output_Retry_Max'Result <= Max_Output_Retry_Count
         and then
           (if Configured_Max <= Max_Output_Retry_Count then
              Effective_Output_Retry_Max'Result = Configured_Max
            else
              Effective_Output_Retry_Max'Result = Max_Output_Retry_Count);

   --  Classify the HTTP result before the durable spool chooses its state
   --  transition.  A 421 means that this exact authority cannot accept the
   --  queued request; replaying the unchanged inbox URL is therefore
   --  terminal, including when an obsolete local alias points back to this
   --  same Stabbypossum process.
   function Classify_Output_Delivery
     (Status   : Integer;
      No_Retry : Boolean) return Output_Delivery_Result
   with
     Global => null,
     Post =>
       (if Status in 200 .. 299 then
          Classify_Output_Delivery'Result = Output_Delivered
        elsif No_Retry
          or else Status in 400 | 401 | 403 | 404 | 405 | 410 | 421 | 422
          or else Status < 0
        then
          Classify_Output_Delivery'Result = Output_Permanent_Failure
        else
          Classify_Output_Delivery'Result = Output_Retryable_Failure);

end Stabbypossum_Queue_Worker_Helpers;
