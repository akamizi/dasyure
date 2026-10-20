package Stabbypossum_C2S_Congestion_Helpers
  with SPARK_Mode
is
   pragma Pure;

   --  Pure control law for the authenticated C2S congestion window.
   --  The runtime adapter owns the protected mutable state; this package
   --  owns every classification and AIMD/RTT decision made from it.

   --  One authenticated request plus three burst slots keeps a single Web UI
   --  navigation from collapsing into 429s after unrelated latency spikes.
   Min_Window_Size : constant Positive := 4;
   Max_Window_Size : constant Positive := 512;
   Max_Sample_Micros : constant Positive := 60_000_000;
   Min_Congestion_Margin_Micros : constant Positive := 10_000;

   subtype Window_Size is
     Positive range Min_Window_Size .. Max_Window_Size;
   subtype In_Flight_Count is Natural range 0 .. Max_Window_Size;
   subtype RTT_Micros is Positive range 1 .. Max_Sample_Micros;
   subtype RTT_Variance_Micros is Natural range 0 .. Max_Sample_Micros;
   subtype Ack_Credit_Count is Natural range 0 .. Max_Window_Size;

   Initial_Window : constant Window_Size := 10;
   Initial_SRTT_Micros : constant RTT_Micros := 100_000;
   Initial_RTTVAR_Micros : constant RTT_Variance_Micros := 50_000;

   type Window_State is record
      In_Flight       : In_Flight_Count := 0;
      Window          : Window_Size := Initial_Window;
      SRTT_Micros     : RTT_Micros := Initial_SRTT_Micros;
      RTTVAR_Micros   : RTT_Variance_Micros := Initial_RTTVAR_Micros;
      Ack_Credit      : Ack_Credit_Count := 0;
      Was_Saturated   : Boolean := False;
   end record;

   Initial_State : constant Window_State :=
     (In_Flight     => 0,
      Window        => Initial_Window,
      SRTT_Micros   => Initial_SRTT_Micros,
      RTTVAR_Micros => Initial_RTTVAR_Micros,
      Ack_Credit    => 0,
      Was_Saturated => False);

   function State_Valid (State : Window_State) return Boolean
     with
       Global => null,
       Post   => State_Valid'Result = (State.Ack_Credit < State.Window);

   function Is_C2S_API_URI (URI : String) return Boolean
     with
       Global => null,
       Post   =>
         Is_C2S_API_URI'Result =
           (URI'Length >= 8
            and then
              (URI (URI'First .. URI'First + 7) = "/api/v1/"
               or else URI (URI'First .. URI'First + 7) = "/api/v2/"));

   function Clamp_Sample (Elapsed_Micros : Positive) return RTT_Micros
     with
       Global => null,
       Post   =>
         Clamp_Sample'Result =
           Positive'Min (Elapsed_Micros, Max_Sample_Micros);

   function Congestion_Detected
     (State          : Window_State;
      Elapsed_Micros : Positive) return Boolean
     with
       Global => null;

   function Can_Acquire (State : Window_State) return Boolean
     with
       Global => null,
       Post   =>
         Can_Acquire'Result = (State.In_Flight < State.Window);

   function After_Acquire (State : Window_State) return Window_State
     with
       Global => null,
       Pre    => State_Valid (State) and then Can_Acquire (State),
       Post   =>
         State_Valid (After_Acquire'Result)
         and then
         After_Acquire'Result.In_Flight = State.In_Flight + 1
         and then After_Acquire'Result.Window = State.Window
         and then After_Acquire'Result.SRTT_Micros = State.SRTT_Micros
         and then After_Acquire'Result.RTTVAR_Micros = State.RTTVAR_Micros
         and then After_Acquire'Result.Ack_Credit = State.Ack_Credit
         and then
           After_Acquire'Result.Was_Saturated =
             (State.Was_Saturated
              or else State.In_Flight + 1 = State.Window);

   function After_Completion
     (State          : Window_State;
      Elapsed_Micros : Positive) return Window_State
     with
       Global => null,
       Pre    => State_Valid (State) and then State.In_Flight > 0,
       Post   =>
         State_Valid (After_Completion'Result)
         and then After_Completion'Result.In_Flight = State.In_Flight - 1
         and then
           After_Completion'Result.Window =
             (if Congestion_Detected (State, Elapsed_Micros) then
                 Window_Size'Max (Min_Window_Size, State.Window / 2)
              elsif State.Was_Saturated
                and then State.Window < Max_Window_Size
                and then State.Ack_Credit + 1 >= State.Window
              then State.Window + 1
              else State.Window);

end Stabbypossum_C2S_Congestion_Helpers;
