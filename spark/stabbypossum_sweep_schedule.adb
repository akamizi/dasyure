package body Stabbypossum_Sweep_Schedule
  with SPARK_Mode
is

   function Elapsed (From : Epoch_Seconds; To : Epoch_Seconds)
      return Clock_Seconds
   is
   begin
      if To <= From then
         return 0;
      elsif To - From >= Epoch_Seconds (Clock_Seconds'Last) then
         return Clock_Seconds'Last;
      end if;

      return Clock_Seconds (To - From);
   end Elapsed;

   function Is_Due (Since : Clock_Seconds; Every : Interval_Seconds)
      return Boolean
   is
   begin
      return Since >= Every;
   end Is_Due;

end Stabbypossum_Sweep_Schedule;
