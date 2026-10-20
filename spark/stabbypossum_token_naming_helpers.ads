package Stabbypossum_Token_Naming_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Token_Directory_Name : constant String := "token";

   function Token_File_Name (ID : String) return String
     with
       Global => null,
       Pre    => ID'First = 1 and then ID'Length <= 4_096,
       Post   => Token_File_Name'Result = ID & ".json";

end Stabbypossum_Token_Naming_Helpers;
