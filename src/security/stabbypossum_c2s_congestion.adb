with Stabbypossum_C2S_Congestion_Helpers;

package body Stabbypossum_C2S_Congestion is

   package Decisions renames Stabbypossum_C2S_Congestion_Helpers;

   function To_Snapshot
     (State : Decisions.Window_State) return Window_Snapshot
   is
   begin
      return
        (In_Flight     => State.In_Flight,
         Window        => State.Window,
         SRTT_Micros   => State.SRTT_Micros,
         RTTVAR_Micros => State.RTTVAR_Micros,
         Ack_Credit    => State.Ack_Credit,
         Was_Saturated => State.Was_Saturated);
   end To_Snapshot;

   protected Window_Controller is
      procedure Try_Acquire
        (Acquired : out Boolean;
         Snapshot : out Window_Snapshot);
      procedure Release
        (Elapsed_Micros : Positive;
         Event          : out Window_Event;
         Snapshot       : out Window_Snapshot);
   private
      State : Decisions.Window_State := Decisions.Initial_State;
   end Window_Controller;

   protected body Window_Controller is
      procedure Try_Acquire
        (Acquired : out Boolean;
         Snapshot : out Window_Snapshot) is
      begin
         Acquired := Decisions.Can_Acquire (State);
         if Acquired then
            State := Decisions.After_Acquire (State);
         end if;
         Snapshot := To_Snapshot (State);
      end Try_Acquire;

      procedure Release
        (Elapsed_Micros : Positive;
         Event          : out Window_Event;
         Snapshot       : out Window_Snapshot)
      is
         Old_Window : constant Positive := State.Window;
      begin
         --  Every successful Try_Acquire is paired by the HTTP boundary
         --  with exactly one Release, including its exception path.
         if State.In_Flight = 0 then
            raise Program_Error with "C2S congestion slot release without acquire";
         end if;

         State := Decisions.After_Completion (State, Elapsed_Micros);

         if State.Window > Old_Window then
            Event := Window_Increased;
         elsif State.Window < Old_Window then
            Event := Window_Decreased;
         else
            Event := Window_Stable;
         end if;
         Snapshot := To_Snapshot (State);
      end Release;
   end Window_Controller;

   procedure Try_Acquire
     (Acquired : out Boolean;
      Snapshot : out Window_Snapshot) is
   begin
      Window_Controller.Try_Acquire (Acquired, Snapshot);
   end Try_Acquire;

   procedure Release
     (Elapsed_Micros : Positive;
      Event          : out Window_Event;
      Snapshot       : out Window_Snapshot) is
   begin
      Window_Controller.Release (Elapsed_Micros, Event, Snapshot);
   end Release;

end Stabbypossum_C2S_Congestion;
