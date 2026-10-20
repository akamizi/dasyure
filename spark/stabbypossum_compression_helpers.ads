package Stabbypossum_Compression_Helpers
  with SPARK_Mode
is
   pragma Pure;
   function Accepts_GZip (Value : String) return Boolean with Global => null;

   function Is_Compressible_Content_Type
     (Content_Type : String) return Boolean
   with Global => null;

   function Header_Contains_Token
     (Value : String;
      Token : String) return Boolean
   with Global => null;
end Stabbypossum_Compression_Helpers;
