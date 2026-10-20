package Stabbypossum_Mastoapi_Classification_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Is_Remote_Status_Type (Kind : String) return Boolean
     with Global => null;

   function Is_Timeline_Status_Type (Kind : String) return Boolean
     with Global => null;

   function Masto_Date_Has_Enough_Length (Value : String) return Boolean
     with
       Global => null,
       Post => Masto_Date_Has_Enough_Length'Result = (Value'Length >= 19);

   function Masto_Date_From_ISO (Value : String) return String
     with
       Global => null,
       Pre  =>
         Value'First = 1
         and then Value'Length >= 19
         and then Value'Length <= 1_000,
       Post => Masto_Date_From_ISO'Result'Length = 24;

   function Masto_ID_MD5 (Value : String) return String
     with
       Global => null,
       Post =>
         Masto_ID_MD5'Result'Length =
           (if Value'Length >= 32 then 32 else Value'Length);

end Stabbypossum_Mastoapi_Classification_Helpers;
