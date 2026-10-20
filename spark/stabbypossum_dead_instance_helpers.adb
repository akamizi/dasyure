package body Stabbypossum_Dead_Instance_Helpers
  with SPARK_Mode
is

   function Effective_Days (Configured : Natural) return Threshold_Days is
     (if Configured in Threshold_Days then Configured else Default_Days);

   function Decide_Failure
     (Has_Suspect   : Boolean;
      First_Failure : Epoch_Seconds;
      Now           : Epoch_Seconds;
      Days          : Threshold_Days) return Failure_Step
   is
   begin
      if not Has_Suspect then
         return Open_Suspect;
      elsif Now >= First_Failure
        and then Now - First_Failure
          >= Long_Long_Integer (Days) * Seconds_Per_Day
      then
         return Declare_Dead;
      end if;
      return Extend_Suspect;
   end Decide_Failure;

end Stabbypossum_Dead_Instance_Helpers;
