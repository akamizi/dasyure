package body Stabbypossum_C2S_Congestion_Helpers
  with SPARK_Mode
is
   function Is_C2S_API_URI (URI : String) return Boolean is
   begin
      return URI'Length >= 8
        and then
          (URI (URI'First .. URI'First + 7) = "/api/v1/"
           or else URI (URI'First .. URI'First + 7) = "/api/v2/");
   end Is_C2S_API_URI;

   function State_Valid (State : Window_State) return Boolean is
   begin
      return State.Ack_Credit < State.Window;
   end State_Valid;

   function Clamp_Sample (Elapsed_Micros : Positive) return RTT_Micros is
   begin
      return Positive'Min (Elapsed_Micros, Max_Sample_Micros);
   end Clamp_Sample;

   function Absolute_Difference
     (Left, Right : RTT_Micros) return RTT_Variance_Micros
     with
       Post =>
         Absolute_Difference'Result =
           (if Left >= Right then Left - Right else Right - Left)
   is
   begin
      if Left >= Right then
         return Left - Right;
      end if;
      return Right - Left;
   end Absolute_Difference;

   function Congestion_Detected
     (State          : Window_State;
      Elapsed_Micros : Positive) return Boolean
   is
      Sample : constant RTT_Micros := Clamp_Sample (Elapsed_Micros);
      Margin : constant Natural :=
        Natural'Max
          (Min_Congestion_Margin_Micros, 4 * State.RTTVAR_Micros);
      Threshold : constant Natural :=
        State.SRTT_Micros + Margin;
   begin
      --  TCP-style RTO signal: compare the new sample against the prior
      --  smoothed RTT plus four times its smoothed variation. As in TCP's
      --  RTO calculation, a fixed clock/scheduling granularity prevents a
      --  variance rounded down to zero from treating a microsecond of jitter
      --  as congestion. The sample is evaluated before it is folded in.
      return Sample > Threshold;
   end Congestion_Detected;

   function Can_Acquire (State : Window_State) return Boolean is
   begin
      return State.In_Flight < State.Window;
   end Can_Acquire;

   function After_Acquire (State : Window_State) return Window_State is
      Result : Window_State := State;
   begin
      Result.In_Flight := State.In_Flight + 1;
      Result.Was_Saturated :=
        State.Was_Saturated or else Result.In_Flight = State.Window;
      return Result;
   end After_Acquire;

   function After_Completion
     (State          : Window_State;
      Elapsed_Micros : Positive) return Window_State
   is
      Sample : constant RTT_Micros := Clamp_Sample (Elapsed_Micros);
      Deviation : constant RTT_Variance_Micros :=
        Absolute_Difference (Sample, State.SRTT_Micros);
      Congested : constant Boolean :=
        Congestion_Detected (State, Elapsed_Micros);
      Result : Window_State := State;
   begin
      Result.In_Flight := State.In_Flight - 1;

      --  RFC 6298-style smoothing constants: alpha=1/8, beta=1/4.
      Result.SRTT_Micros :=
        RTT_Micros ((7 * State.SRTT_Micros + Sample) / 8);
      Result.RTTVAR_Micros :=
        RTT_Variance_Micros
          ((3 * State.RTTVAR_Micros + Deviation) / 4);

      if Congested then
         --  Multiplicative decrease. Existing requests may temporarily
         --  exceed the reduced window; Can_Acquire then holds the gate
         --  closed until those requests drain naturally.
         Result.Window :=
           Window_Size'Max (Min_Window_Size, State.Window / 2);
         Result.Ack_Credit := 0;
         Result.Was_Saturated := False;
      elsif State.Was_Saturated and then State.Window < Max_Window_Size then
         --  Additive increase: one new slot only after one full window's
         --  worth of successful completions, and only if the client had
         --  actually filled the existing window.
         if State.Ack_Credit + 1 >= State.Window then
            Result.Window := State.Window + 1;
            Result.Ack_Credit := 0;
            Result.Was_Saturated := False;
         else
            Result.Ack_Credit := State.Ack_Credit + 1;
         end if;
      elsif State.Window = Max_Window_Size then
         Result.Ack_Credit := 0;
         if Result.In_Flight = 0 then
            Result.Was_Saturated := False;
         end if;
      end if;

      return Result;
   end After_Completion;

end Stabbypossum_C2S_Congestion_Helpers;
