package Stabbypossum_Cookie_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Cookie_Header_Length : constant Natural := 16_384;

   Max_Cookie_Name_Length : constant Natural := 256;

   function Cookie_Value (Header, Name : String) return String
     with
       Global => null,
       Pre =>
         Header'First = 1
         and then Header'Length <= Max_Cookie_Header_Length
         and then Name'First = 1
         and then Name'Length <= Max_Cookie_Name_Length;

end Stabbypossum_Cookie_Helpers;
