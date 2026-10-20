package Stabbypossum_C2S_Congestion is

   --  Concurrent runtime adapter for the single server-wide authenticated
   --  C2S congestion window. All control decisions live in the dedicated
   --  SPARK helper; this package only serializes access to its state.

   type Window_Event is (Window_Stable, Window_Increased, Window_Decreased);

   type Window_Snapshot is record
      In_Flight     : Natural;
      Window        : Positive;
      SRTT_Micros   : Positive;
      RTTVAR_Micros : Natural;
      Ack_Credit    : Natural;
      Was_Saturated : Boolean;
   end record;

   procedure Try_Acquire
     (Acquired : out Boolean;
      Snapshot : out Window_Snapshot);
   --  Acquired=False means the current congestion window is full and no
   --  slot was taken. Snapshot always describes the state after the attempt.

   procedure Release
     (Elapsed_Micros : Positive;
      Event          : out Window_Event;
      Snapshot       : out Window_Snapshot);
   --  Releases exactly one previously-acquired slot, folds the completed
   --  request's RTT into SRTT/RTTVAR and applies the AIMD transition.

end Stabbypossum_C2S_Congestion;
