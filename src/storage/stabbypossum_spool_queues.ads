--  The spool states kept in memory -- tmp, ingress, validation, ready,
--  local and the eight lanes egress-0 .. egress-7 -- each one bounded
--  queue: a channel from whoever moves a message into the state to the
--  state's one worker, nothing more (doc/spool-memory.md).
--
--  A queue is a FIFO proved in SPARK (spark/stabbypossum_ring.ads:
--  order, nothing lost, nothing copied, bounded) inside a protected
--  object that only excludes and waits.
--  Next to each queue is its place count: a message holds one place of
--  its state from before it is written into the state until after it has
--  left it, so the move into a state can never find the queue full once
--  the place is taken, and the place is taken before anything is written
--  anywhere.  A full state refuses the place, visibly, and the producer
--  keeps the message where it is.
--
--  The places are what admission counts; the ring is how many messages
--  the queue can hold, sized to the most places any release has shipped
--  for the state, so a journal written under higher limits is queued
--  whole at the start (Reserve_Over_Limit) and Put never waits.
--
--  The states share nothing: each has its own queue object and its own
--  place count, and no operation here touches two states.  Nothing here
--  does I/O, so no call holds a protected object across one.

with Ada.Strings.Unbounded;

package Stabbypossum_Spool_Queues is

   type Memory_State is
     (Tmp, Ingress, Validation, Ready, Local,
      Egress_0, Egress_1, Egress_2, Egress_3,
      Egress_4, Egress_5, Egress_6, Egress_7);

   subtype Lane_State is Memory_State range Egress_0 .. Egress_7;

   --  The folder name the state had: tmp, ingress, ..., egress-0.
   function Name (State : Memory_State) return String is
     (case State is
        when Tmp => "tmp", when Ingress => "ingress",
        when Validation => "validation", when Ready => "ready",
        when Local => "local",
        when Lane_State =>
          "egress-" & Character'Val
            (Character'Pos ('0') + Memory_State'Pos (State)
             - Memory_State'Pos (Egress_0)));

   --  Places per state, and the payload bytes they may hold: 512 MiB for
   --  all thirteen together (owner, 2026-11-20).  A place is taken only
   --  while the state's bytes are under its budget, so a state passes it
   --  by at most one message.
   Max_Messages : constant array (Memory_State) of Positive :=
     [Tmp        => 4_096, Ingress => 4_096, Validation => 4_096,
      Ready      => 8_192, Local   => 8_192,
      Lane_State => 2_048];
   Max_Bytes : constant array (Memory_State) of Long_Long_Integer :=
     [Tmp        => 64 * 1024 * 1024, Ingress => 64 * 1024 * 1024,
      Validation => 64 * 1024 * 1024, Ready   => 128 * 1024 * 1024,
      Local      => 64 * 1024 * 1024,
      Lane_State => 16 * 1024 * 1024];

   --  How many messages each queue can hold: never fewer than the most
   --  places any release has shipped for the state (1.4.31: ingress and
   --  validation 10,000, ready and local 20,000).  A change of the limits
   --  keeps this, or ships a migration.
   Ring_Capacity : constant array (Memory_State) of Positive :=
     [Tmp        => 4_096, Ingress => 10_000, Validation => 10_000,
      Ready      => 20_000, Local  => 20_000,
      Lane_State => 2_048];

   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   --  A message in a memory state: what its control file held, and where
   --  its last record is in the journal.  Settle_Pending: a publication
   --  handed to tmp's worker before its line was known durable; the
   --  worker settles it first (doc/spool-memory.md, "Into tmp").
   type Message is record
      Queue_ID       : Text;
      Partition      : Text;
      Due_Us         : Long_Long_Integer := 0;
      Payload        : Text;
      Record_Seq     : Long_Long_Integer := 0;
      Bytes          : Long_Long_Integer := 0;
      Settle_Pending : Boolean := False;
   end record;

   --  A place in State, for a message of Bytes; False after Wait if the
   --  state is full.  Wait = 0.0 asks without waiting.
   procedure Reserve
     (State   : Memory_State;
      Bytes   : Long_Long_Integer;
      Wait    : Duration;
      Granted : out Boolean);

   --  A place taken whatever the limit: the start-up only, for a message
   --  the journal says is in State.  The state then refuses Reserve until
   --  it is back under its limit.
   procedure Reserve_Over_Limit
     (State : Memory_State;
      Bytes : Long_Long_Integer);

   --  Gives back a place taken by Reserve for a message that did not go
   --  in, or that has left State.
   procedure Release (State : Memory_State; Bytes : Long_Long_Integer);

   --  Puts a message into State on a place it already holds.  Never
   --  waits: the place guarantees the room.
   procedure Put (State : Memory_State; Item : Message);

   --  The oldest message of State, waiting up to Wait for one.  The
   --  message keeps its place while its worker holds it.
   procedure Take
     (State : Memory_State;
      Item  : out Message;
      Wait  : Duration;
      Got   : out Boolean);

   --  Places taken in State: queued, held by its worker, or on their way
   --  in.
   function Places (State : Memory_State) return Natural;

   --  The places State admits now: Max_Messages, or a test's lower cap.
   function Limit (State : Memory_State) return Positive;

   --  For the stats page: the payload bytes those places hold, and how
   --  many of them are queued, not yet taken by the worker.
   function Bytes (State : Memory_State) return Long_Long_Integer;
   function Queued (State : Memory_State) return Natural;

   --  Test-only: lowers the places of State to Places (never above
   --  Max_Messages).  Called once at start-up from the fault hooks, before
   --  any worker runs; production never calls it.
   procedure Set_Test_Cap (State : Memory_State; Places : Positive);

end Stabbypossum_Spool_Queues;
