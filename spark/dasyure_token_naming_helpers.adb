package body Dasyure_Token_Naming_Helpers
  with SPARK_Mode
is
   function Token_File_Name (ID : String) return String is
   begin
      return ID & ".json";
   end Token_File_Name;

end Dasyure_Token_Naming_Helpers;
