package Stabbypossum_HTTP_Field_Helpers with SPARK_Mode, Pure is
   function Name_Valid (Name : String) return Boolean with Global => null;
   function Value_Valid (Value : String) return Boolean with Global => null;
   function Wire_Size (Bytes, Fields : Natural) return Natural
     with Global => null, Post => Wire_Size'Result >= Bytes;
   function Fits
     (Used, Name_Bytes, Value_Bytes, Limit : Natural) return Boolean
     with Global => null,
       Post => Fits'Result =
         (Used <= Limit
          and then Name_Bytes <= Limit - Used
          and then Value_Bytes <= Limit - Used - Name_Bytes);
end Stabbypossum_HTTP_Field_Helpers;
