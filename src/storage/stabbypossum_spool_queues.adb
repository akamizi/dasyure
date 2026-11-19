with Ada.Containers.Bounded_Synchronized_Queues;
with Ada.Containers.Synchronized_Queue_Interfaces;
with System;

package body Stabbypossum_Spool_Queues is

   package Interfaces_Of_Messages is
     new Ada.Containers.Synchronized_Queue_Interfaces
       (Element_Type => Message);

   package Bounded is new Ada.Containers.Bounded_Synchronized_Queues
     (Queue_Interfaces => Interfaces_Of_Messages,
      Default_Capacity => 20_000);

   --  The places of one state.  A message holds one from before it is
   --  written into the state until it has left it.
   protected type Place_Count
     (Limit  : Positive;
      Budget : Long_Long_Integer)
   is
      entry Reserve (Bytes : Long_Long_Integer);
      procedure Release (Bytes : Long_Long_Integer);
      function Taken return Natural;
      function Held_Bytes return Long_Long_Integer;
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
      end Reserve;

      procedure Release (Bytes : Long_Long_Integer) is
      begin
         if Count > 0 then
            Count := Count - 1;
         end if;
         Used := Long_Long_Integer'Max
           (Used - Long_Long_Integer'Max (Bytes, 0), 0);
      end Release;

      function Taken return Natural is (Count);
      function Held_Bytes return Long_Long_Integer is (Used);
   end Place_Count;

   --  Four states, four queues, four place counts: separate objects, so
   --  a worker waiting on one state never queues behind another.
   Ingress_Queue    : Bounded.Queue
     (Ada.Containers.Count_Type (Max_Messages (Ingress)),
      System.Priority'Last);
   Validation_Queue : Bounded.Queue
     (Ada.Containers.Count_Type (Max_Messages (Validation)),
      System.Priority'Last);
   Ready_Queue      : Bounded.Queue
     (Ada.Containers.Count_Type (Max_Messages (Ready)),
      System.Priority'Last);
   Local_Queue      : Bounded.Queue
     (Ada.Containers.Count_Type (Max_Messages (Local)),
      System.Priority'Last);

   Ingress_Places    : Place_Count
     (Max_Messages (Ingress), Max_Bytes (Ingress));
   Validation_Places : Place_Count
     (Max_Messages (Validation), Max_Bytes (Validation));
   Ready_Places      : Place_Count
     (Max_Messages (Ready), Max_Bytes (Ready));
   Local_Places      : Place_Count
     (Max_Messages (Local), Max_Bytes (Local));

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
   begin
      case State is
         when Ingress    => return Ingress_Places.Taken;
         when Validation => return Validation_Places.Taken;
         when Ready      => return Ready_Places.Taken;
         when Local      => return Local_Places.Taken;
      end case;
   end Places;

   function Bytes (State : Memory_State) return Long_Long_Integer is
   begin
      case State is
         when Ingress    => return Ingress_Places.Held_Bytes;
         when Validation => return Validation_Places.Held_Bytes;
         when Ready      => return Ready_Places.Held_Bytes;
         when Local      => return Local_Places.Held_Bytes;
      end case;
   end Bytes;

   function Queued (State : Memory_State) return Natural is
   begin
      case State is
         when Ingress    => return Natural (Ingress_Queue.Current_Use);
         when Validation => return Natural (Validation_Queue.Current_Use);
         when Ready      => return Natural (Ready_Queue.Current_Use);
         when Local      => return Natural (Local_Queue.Current_Use);
      end case;
   end Queued;

end Stabbypossum_Spool_Queues;
