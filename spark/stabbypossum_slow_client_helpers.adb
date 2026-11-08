package body Stabbypossum_Slow_Client_Helpers
  with SPARK_Mode
is
   function Judge
     (Current  : Phase;
      Elapsed  : Milliseconds;
      Received : Byte_Count) return Verdict is
   begin
      case Current is
         when No_Connection | Answering =>
            return Keep;
         when First_Request =>
            return (if Elapsed > First_Request_MS then Request_Late else Keep);
         when Next_Request =>
            return (if Elapsed > Next_Request_MS then Idle_Too_Long else Keep);
         when Reading_Headers =>
            return (if Elapsed > Headers_MS then Headers_Late else Keep);
         when Awaiting_Body =>
            return (if Elapsed > Body_Start_MS then Body_Late else Keep);
         when Reading_Body =>
            --  Elapsed / 1000 > 2 + Received / 500, without dividing.
            return (if Elapsed * Body_Rate
                       > Body_Start_MS * Body_Rate + Received * 1_000
                    then Body_Too_Slow else Keep);
      end case;
   end Judge;
end Stabbypossum_Slow_Client_Helpers;
