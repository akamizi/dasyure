package body Stabbypossum_Misc_Format_Helpers
  with SPARK_Mode
is

   function Shell_Quote (Value : String) return String is
      Result : String (1 .. Value'Length * 4 + 2) := (others => ' ');
      Last   : Natural := 1;
   begin
      Result (1) := ''';

      for I in Value'Range loop
         if Value (I) = ''' then
            Result (Last + 1 .. Last + 4) := "'\''";
            Last := Last + 4;
         else
            Last := Last + 1;
            Result (Last) := Value (I);
         end if;

         pragma Loop_Invariant (Last <= (I - Value'First + 1) * 4 + 1);
         pragma Loop_Invariant (Last >= (I - Value'First + 1) + 1);
      end loop;

      Last := Last + 1;
      Result (Last) := ''';
      return Result (1 .. Last);
   end Shell_Quote;

   function Checked (Value : Boolean) return String is
   begin
      if Value then
         return " checked";
      end if;

      return "";
   end Checked;

end Stabbypossum_Misc_Format_Helpers;
