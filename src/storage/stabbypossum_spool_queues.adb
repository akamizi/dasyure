with Stabbypossum_Ring;

package body Stabbypossum_Spool_Queues is

   --  The FIFO of a state, proved (spark/stabbypossum_ring.ads): order,
   --  nothing lost, nothing copied, bounded.  One ring is as large as
   --  the largest state; each state's places keep it to its own limit.
   package Message_Rings is new Stabbypossum_Ring
     (Element  => Message,
      Default  => (others => <>),
      Capacity => 20_000);

   --  What the stats page and the watchdog read: one cell per state for
   --  each figure, written only inside that state's own protected
   --  operations, read with no lock at all.
   type Count_Cells is array (Memory_State) of Natural
     with Atomic_Components;
   type Byte_Cells is array (Memory_State) of Long_Long_Integer
     with Atomic_Components;
   Places_Cell : Count_Cells := [others => 0];
   Bytes_Cell  : Byte_Cells := [others => 0];
   Queued_Cell : Count_Cells := [others => 0];

   --  Excludes and waits, nothing more: every change of the ring is one
   --  call of the proved package.  Enqueue waits while the ring is full,
   --  which a held place makes impossible.
   protected type Queue_Box (Which : Memory_State) is
      entry Enqueue (Item : Message);
      entry Dequeue (Item : out Message);
   private
      Items : Message_Rings.Ring;
   end Queue_Box;

   protected body Queue_Box is
      entry Enqueue (Item : Message)
        when not Message_Rings.Is_Full (Items) is
      begin
         Message_Rings.Put (Items, Item);
         Queued_Cell (Which) := Message_Rings.Length (Items);
      end Enqueue;

      entry Dequeue (Item : out Message)
        when not Message_Rings.Is_Empty (Items) is
      begin
         Message_Rings.Take (Items, Item);
         Queued_Cell (Which) := Message_Rings.Length (Items);
      end Dequeue;
   end Queue_Box;

   --  The places of one state.  A message holds one from before it is
   --  written into the state until it has left it.
   protected type Place_Count
     (Which  : Memory_State;
      Limit  : Positive;
      Budget : Long_Long_Integer)
   is
      entry Reserve (Bytes : Long_Long_Integer);
      procedure Release (Bytes : Long_Long_Integer);
   private
      Count : Natural := 0;
      Used  : Long_Long_Integer := 0;
   end Place_Count;

   protected body Place_Count is
      entry Reserve (Bytes : Long_Long_Integer)
        when Count < Limit and then Used < Budget is
      begin
         Count := Count + 1;
         Used := Used + Long_Long_Integer'Max (Bytes, 0);
         Places_Cell (Which) := Count;
         Bytes_Cell (Which) := Used;
      end Reserve;

      procedure Release (Bytes : Long_Long_Integer) is
      begin
         if Count > 0 then
            Count := Count - 1;
         end if;
         Used := Long_Long_Integer'Max
           (Used - Long_Long_Integer'Max (Bytes, 0), 0);
         Places_Cell (Which) := Count;
         Bytes_Cell (Which) := Used;
      end Release;

   end Place_Count;

   --  Four states, four queues, four place counts: separate objects, so
   --  a worker waiting on one state never queues behind another.
   Ingress_Queue    : Queue_Box (Ingress);
   Validation_Queue : Queue_Box (Validation);
   Ready_Queue      : Queue_Box (Ready);
   Local_Queue      : Queue_Box (Local);

   Ingress_Places    : Place_Count
     (Ingress, Max_Messages (Ingress), Max_Bytes (Ingress));
   Validation_Places : Place_Count
     (Validation, Max_Messages (Validation), Max_Bytes (Validation));
   Ready_Places      : Place_Count
     (Ready, Max_Messages (Ready), Max_Bytes (Ready));
   Local_Places      : Place_Count
     (Local, Max_Messages (Local), Max_Bytes (Local));

   procedure Reserve
     (State   : Memory_State;
      Bytes   : Long_Long_Integer;
      Wait    : Duration;
      Granted : out Boolean)
   is
   begin
      Granted := False;
      case State is
         when Ingress =>
            select
               Ingress_Places.Reserve (Bytes);
               Granted := True;
            or
               delay Wait;
            end select;
         when Validation =>
            select
               Validation_Places.Reserve (Bytes);
               Granted := True;
            or
               delay Wait;
            end select;
         when Ready =>
            select
               Ready_Places.Reserve (Bytes);
               Granted := True;
            or
               delay Wait;
            end select;
         when Local =>
            select
               Local_Places.Reserve (Bytes);
               Granted := True;
            or
               delay Wait;
            end select;
      end case;
   end Reserve;

   procedure Release (State : Memory_State; Bytes : Long_Long_Integer) is
   begin
      case State is
         when Ingress    => Ingress_Places.Release (Bytes);
         when Validation => Validation_Places.Release (Bytes);
         when Ready      => Ready_Places.Release (Bytes);
         when Local      => Local_Places.Release (Bytes);
      end case;
   end Release;

   procedure Put (State : Memory_State; Item : Message) is
   begin
      --  The place is held, so the queue has room: Enqueue does not wait.
      case State is
         when Ingress    => Ingress_Queue.Enqueue (Item);
         when Validation => Validation_Queue.Enqueue (Item);
         when Ready      => Ready_Queue.Enqueue (Item);
         when Local      => Local_Queue.Enqueue (Item);
      end case;
   end Put;

   procedure Take
     (State : Memory_State;
      Item  : out Message;
      Wait  : Duration;
      Got   : out Boolean)
   is
   begin
      Got := False;
      case State is
         when Ingress =>
            select
               Ingress_Queue.Dequeue (Item);
               Got := True;
            or
               delay Wait;
            end select;
         when Validation =>
            select
               Validation_Queue.Dequeue (Item);
               Got := True;
            or
               delay Wait;
            end select;
         when Ready =>
            select
               Ready_Queue.Dequeue (Item);
               Got := True;
            or
               delay Wait;
            end select;
         when Local =>
            select
               Local_Queue.Dequeue (Item);
               Got := True;
            or
               delay Wait;
            end select;
      end case;
   end Take;

   function Places (State : Memory_State) return Natural is
     (Places_Cell (State));

   function Bytes (State : Memory_State) return Long_Long_Integer is
     (Bytes_Cell (State));

   function Queued (State : Memory_State) return Natural is
     (Queued_Cell (State));

end Stabbypossum_Spool_Queues;
