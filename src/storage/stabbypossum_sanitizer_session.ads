with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Validator;
with Ada.Strings.Unbounded;

with Stabbypossum_Spool_IO.V2;
with Stabbypossum_Spool_Sanitizer;

package Stabbypossum_Sanitizer_Session is
   type Session is limited private;

   type Cycle_Status is
     (Sanitizer_Idle,
      Sanitizer_Processed,
      Sanitizer_Partition_Invalid);

   --  A thread's session: the spool it reads and the generation its
   --  moves carry.  Which partitions there are is not kept here: every
   --  pass lists spool/ and works whatever is there, so a partition born
   --  after startup is seen at the next pass.  delta must be total: a
   --  thread that asked a list which partitions were its own had a delta
   --  whose domain was that list, and twenty-seven payloads once sat in
   --  tmp, in a partition the list did not have.
   procedure Open
     (State      : in out Session;
      Base       : String;
      Generation : String);

   --  Visit the partitions in strict round-robin order, starting after the
   --  one the last pass worked.  Exactly one control is sanitized per call,
   --  so a busy authority cannot starve the others.
   procedure Process_One
     (State  : in out Session;
      Now_Us : Stabbypossum_Spool_IO.V2.V2_Timestamp;
      Status : out Cycle_Status;
      Result : out Stabbypossum_Spool_Sanitizer.Sanitizer_Result);

   --  Same round-robin, for validation.
   procedure Validate_One
     (State  : in out Session;
      Config : Stabbypossum_Server_Config.Server_Config;
      Now_Us : Stabbypossum_Spool_IO.V2.V2_Timestamp;
      Status : out Cycle_Status;
      Result : out Stabbypossum_Spool_Validator.Validator_Result);

   --  The whole of what a timed folder's worker does: take one payload
   --  from Folder whose hour has come, and move it to Target.  No
   --  judgement about the payload is made here -- the folder is a clock
   --  and nothing else.
   --
   --  Four folders use this, one line of the table each:
   --    tarpit     -> ingress   the delay is over
   --    scheduling -> ready     its hour has come
   --    deferred   -> egress    its hour has come, try again
   --    stalled    -> local     its hour has come, try again
   procedure Promote_One
     (State  : in out Session;
      Folder : Stabbypossum_Spool_IO.V2.V2_Stage;
      Target : Stabbypossum_Spool_IO.V2.V2_State;
      Reason : Stabbypossum_Spool_IO.V2.V2_Reason;
      Now_Us : Stabbypossum_Spool_IO.V2.V2_Timestamp;
      Status : out Cycle_Status);

   --  tmp -> Tmp_Worker.  Everything that arrives from outside is
   --  written here and nowhere else; this reads the payload and moves
   --  it to the folder it belongs in.  Five lines of the table:
   --
   --    terminal     it does not decode
   --    tarpit       from another instance, and that instance is opaque
   --                 or the Bayesian gives it a bad reputation
   --    ingress      from another instance, hour passed, well formed
   --    scheduling   written here, hour in the future
   --    ready        written here, hour passed
   --
   --  The tarpit rule is a question about the sender's instance, not a
   --  timestamp.  It was written as "due in the future" once, which is
   --  what the hold used to be encoded as, and that made the rule
   --  unreadable: a lookup hidden inside a clock.
   --
   --  Once tmp is in memory the worker takes from its queue, waiting up
   --  to Wait for a message.
   procedure Route_One
     (State  : in out Session;
      Config : Stabbypossum_Server_Config.Server_Config;
      Now_Us : Stabbypossum_Spool_IO.V2.V2_Timestamp;
      Status : out Cycle_Status;
      Wait   : Duration := 60.0);

   --  rate: a payload whose hour has come goes to ready when every
   --  window it is counted in has room, waits for the hour one will,
   --  or stops in terminal when its sender is blocked or it waited too
   --  long.  One task calls this, so the counts have one writer.
   --  One pass of a lane's room while the lanes are in memory: one
   --  listing of each partition's room, each due control read once;
   --  work goes back to ready, outputs to the lane's door until the lane
   --  refuses a place, after which the outputs are passed over (Held
   --  counts them) and the lane wakes the room when it has room.
   procedure Promote_Room
     (State  : in out Session;
      Folder : Stabbypossum_Spool_IO.V2.V2_Stage;
      Now_Us : Stabbypossum_Spool_IO.V2.V2_Timestamp;
      Status : out Cycle_Status;
      Held   : out Natural);

   procedure Rate_One
     (State  : in out Session;
      Config : Stabbypossum_Server_Config.Server_Config;
      Now_Us : Stabbypossum_Spool_IO.V2.V2_Timestamp;
      Status : out Cycle_Status);

   --  After an idle Promote_One or Rate_One: the earliest hour at which
   --  something in the folder falls due, over every partition; 0 when
   --  the folder holds nothing that waits.
   function Next_Due
     (State : Session) return Stabbypossum_Spool_IO.V2.V2_Timestamp;

private
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   --  Last is where the round-robin stands, not a copy of the disk: the
   --  next pass starts after it, whatever partitions there are by then.
   type Session is limited record
      Base       : Text;
      Generation : Text;
      Last       : Text;
      Next_Due   : Stabbypossum_Spool_IO.V2.V2_Timestamp := 0;
   end record;
end Stabbypossum_Sanitizer_Session;
