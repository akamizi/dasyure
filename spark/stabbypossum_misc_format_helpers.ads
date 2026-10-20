package Stabbypossum_Misc_Format_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Shell_Quote_Input_Length : constant Natural := 65_536;

   function Shell_Quote (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Shell_Quote_Input_Length,
       Post => Shell_Quote'Result'Length >= Value'Length + 2;

   function Checked (Value : Boolean) return String
     with
       Global => null,
       Post =>
         Checked'Result = (if Value then " checked" else "");

end Stabbypossum_Misc_Format_Helpers;
