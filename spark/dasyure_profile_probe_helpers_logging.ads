with Dasyure_Profile_Probe_Helpers;

package Dasyure_Profile_Probe_Helpers_Logging
  with SPARK_Mode => Off
is
   function Classify_Public_Search_Response_With_Log
     (Status        : Integer;
      Payload       : String;
      Actor_URL     : String;
      Account_Query : String) return
        Dasyure_Profile_Probe_Helpers.Profile_Probe_Decision;
end Dasyure_Profile_Probe_Helpers_Logging;
