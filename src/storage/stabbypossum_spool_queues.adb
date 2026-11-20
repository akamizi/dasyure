with Stabbypossum_Ring;

package body Stabbypossum_Spool_Queues is

   --  What the stats page and the watchdog read: one cell per state for
   --  each figure, written only inside that state's own protected
   --  operations, read with no lock at all.
   type Count_Cells is array (Memory_State) of Natural
     with Atomic_Components;
   type Byte_Cells is array (Memory_State) of Long_Long_Integer
     with Atomic_Components;
   type Limit_Cells is array (Memory_State) of Positive
     with Atomic_Components;
   Places_Cell : Count_Cells := [others => 0];
   Bytes_Cell  : Byte_Cells := [others => 0];
   Queued_Cell : Count_Cells := [others => 0];
   Limit_Cell  : Limit_Cells := [for S in Memory_State => Max_Messages (S)];

   --  The queue of a state, of one capacity: excludes and waits, nothing
   --  more; every change of the ring is one call of the proved package.
   --  Enqueue waits while the ring is full, which a held place makes
   --  impossible (the ring is never smaller than the places).
   generic
      Capacity : Positive;
   package Boxes is
      package Message_Rings is new Stabbypossum_Ring
        (Element  => Message,
         Default  => (others => <>),
         Capacity => Capacity);
      protected type Queue_Box is
         entry Enqueue (Which : Memory_State; Item : Message);
         entry Dequeue (Which : Memory_State; Item : out Message);
      private
         Items : Message_Rings.Ring;
      end Queue_Box;
   end Boxes;

   package body Boxes is
      protected body Queue_Box is
         entry Enqueue (Which : Memory_State; Item : Message)
           when not Message_Rings.Is_Full (Items) is
         begin
            Message_Rings.Put (Items, Item);
            Queued_Cell (Which) := Message_Rings.Length (Items);
         end Enqueue;

         entry Dequeue (Which : Memory_State; Item : out Message)
           when not Message_Rings.Is_Empty (Items) is
         begin
            Message_Rings.Take (Items, Item);
            Queued_Cell (Which) := Message_Rings.Length (Items);
         end Dequeue;
      end Queue_Box;
   end Boxes;

   package Boxes_20000 is new Boxes (Ring_Capacity (Ready));
   package Boxes_10000 is new Boxes (Ring_Capacity (Ingress));
   package Boxes_4096 is new Boxes (Ring_Capacity (Tmp));
   package Boxes_2048 is new Boxes (Ring_Capacity (Egress_0));

   --  The places of one state.  A message holds one from before it is
   --  written into the state until it has left it.
   protected type Place_Count is
      procedure Init (State : Memory_State);
      entry Reserve (Bytes : Long_Long_Integer);
      procedure Reserve_Over_Limit (Bytes : Long_Long_Integer);
      procedure Release (Bytes : Long_Long_Integer);
      procedure Set_Limit (Places : Positive);
   private
      Which  : Memory_State := Tmp;
      Cap    : Positive := 1;
      Budget : Long_Long_Integer := 0;
      Count  : Natural := 0;
      Used   : Long_Long_Integer := 0;
   end Place_Count;

   protected body Place_Count is
      procedure Init (State : Memory_State) is
      begin
         Which := State;
         Cap := Max_Messages (State);
         Budget := Max_Bytes (State);
         Limit_Cell (Which) := Cap;
      end Init;

      entry Reserve (Bytes : Long_Long_Integer)
        when Count < Cap and then Used < Budget is
      begin
         Count := Count + 1;
         Used := Used + Long_Long_Integer'Max (Bytes, 0);
         Places_Cell (Which) := Count;
         Bytes_Cell (Which) := Used;
      end Reserve;

      procedure Reserve_Over_Limit (Bytes : Long_Long_Integer) is
      begin
         Count := Count + 1;
         Used := Used + Long_Long_Integer'Max (Bytes, 0);
         Places_Cell (Which) := Count;
         Bytes_Cell (Which) := Used;
      end Reserve_Over_Limit;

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

      procedure Set_Limit (Places : Positive) is
      begin
         Cap := Positive'Min (Places, Max_Messages (Which));
         Limit_Cell (Which) := Cap;
      end Set_Limit;
   end Place_Count;

   --  One queue and one place count per state: separate protected
   --  objects, so a worker waiting on one state never queues behind
   --  another.
   Tmp_Queue        : Boxes_4096.Queue_Box;
   Ingress_Queue    : Boxes_10000.Queue_Box;
   Validation_Queue : Boxes_10000.Queue_Box;
   Ready_Queue      : Boxes_20000.Queue_Box;
   Local_Queue      : Boxes_20000.Queue_Box;
   Lane_Queues      : array (Lane_State) of Boxes_2048.Queue_Box;

   State_Places : array (Memory_State) of Place_Count;

   procedure Reserve
     (State   : Memory_State;
      Bytes   : Long_Long_Integer;
      Wait    : Duration;
      Granted : out Boolean)
   is
   begin
      Granted := False;
      if Wait <= 0.0 then
         select
            State_Places (State).Reserve (Bytes);
            Granted := True;
         else
            null;
         end select;
      else
         select
            State_Places (State).Reserve (Bytes);
            Granted := True;
         or
            delay Wait;
         end select;
      end if;
   end Reserve;

   procedure Reserve_Over_Limit
     (State : Memory_State;
      Bytes : Long_Long_Integer) is
   begin
      State_Places (State).Reserve_Over_Limit (Bytes);
   end Reserve_Over_Limit;

   procedure Release (State : Memory_State; Bytes : Long_Long_Integer) is
   begin
      State_Places (State).Release (Bytes);
   end Release;

   procedure Put (State : Memory_State; Item : Message) is
   begin
      --  The place is held, so the queue has room: Enqueue does not wait.
      case State is
         when Tmp        => Tmp_Queue.Enqueue (State, Item);
         when Ingress    => Ingress_Queue.Enqueue (State, Item);
         when Validation => Validation_Queue.Enqueue (State, Item);
         when Ready      => Ready_Queue.Enqueue (State, Item);
         when Local      => Local_Queue.Enqueue (State, Item);
         when Lane_State => Lane_Queues (State).Enqueue (State, Item);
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
         when Tmp =>
            select
               Tmp_Queue.Dequeue (State, Item);
               Got := True;
            or
               delay Wait;
            end select;
         when Ingress =>
            select
               Ingress_Queue.Dequeue (State, Item);
               Got := True;
            or
               delay Wait;
            end select;
         when Validation =>
            select
               Validation_Queue.Dequeue (State, Item);
               Got := True;
            or
               delay Wait;
            end select;
         when Ready =>
            select
               Ready_Queue.Dequeue (State, Item);
               Got := True;
            or
               delay Wait;
            end select;
         when Local =>
            select
               Local_Queue.Dequeue (State, Item);
               Got := True;
            or
               delay Wait;
            end select;
         when Lane_State =>
            select
               Lane_Queues (State).Dequeue (State, Item);
               Got := True;
            or
               delay Wait;
            end select;
      end case;
   end Take;

   function Places (State : Memory_State) return Natural is
     (Places_Cell (State));

   function Limit (State : Memory_State) return Positive is
     (Limit_Cell (State));

   function Bytes (State : Memory_State) return Long_Long_Integer is
     (Bytes_Cell (State));

   function Queued (State : Memory_State) return Natural is
     (Queued_Cell (State));

   procedure Set_Test_Cap (State : Memory_State; Places : Positive) is
   begin
      State_Places (State).Set_Limit (Places);
   end Set_Test_Cap;

begin
   for S in Memory_State loop
      State_Places (S).Init (S);
   end loop;
end Stabbypossum_Spool_Queues;
