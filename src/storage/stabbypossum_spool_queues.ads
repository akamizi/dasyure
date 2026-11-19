--  The four spool states kept in memory -- ingress, validation, ready,
--  local -- each one bounded queue: a channel from whoever moves a
--  message into the state to the state's one worker, nothing more.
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
--  The four states share nothing: each has its own queue object and its
--  own place count, and no operation here touches two states.  Nothing
--  here does I/O, so no call holds a protected object across one.

with Ada.Strings.Unbounded;

package Stabbypossum_Spool_Queues is

   type Memory_State is (Ingress, Validation, Ready, Local);

   --  Places per state; the bytes are a budget for payloads, which a
   --  state may pass by at most one message.
   Max_Messages : constant array (Memory_State) of Positive :=
     [Ingress => 10_000, Validation => 10_000,
      Ready   => 20_000, Local      => 20_000];
   Max_Bytes : constant array (Memory_State) of Long_Long_Integer :=
     [Ingress => 256 * 1024 * 1024, Validation => 256 * 1024 * 1024,
      Ready   => 256 * 1024 * 1024, Local      => 256 * 1024 * 1024];

   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   --  A message in a memory state: what its control file held, and where
   --  its last record is in the journal.
   type Message is record
      Queue_ID   : Text;
      Partition  : Text;
      Due_Us     : Long_Long_Integer := 0;
      Payload    : Text;
      Record_Seq : Long_Long_Integer := 0;
      Bytes      : Long_Long_Integer := 0;
   end record;

   --  A place in State, for a message of Bytes; False after Wait if the
   --  state is full.  Wait = 0.0 asks without waiting.
   procedure Reserve
     (State   : Memory_State;
      Bytes   : Long_Long_Integer;
      Wait    : Duration;
      Granted : out Boolean);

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
   --  in.  Asked by the state's own worker for its gauge.
   function Places (State : Memory_State) return Natural;

   --  For the stats page: the payload bytes those places hold, and how
   --  many of them are queued, not yet taken by the worker.
   function Bytes (State : Memory_State) return Long_Long_Integer;
   function Queued (State : Memory_State) return Natural;

end Stabbypossum_Spool_Queues;
