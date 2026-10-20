with Interfaces;

package Stabbypossum_Number_Format_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Pad_Width : constant Positive := 4_096;

   function Zero_Pad
     (Value : Long_Long_Integer;
      Width : Positive) return String
     with
       Global => null,
       Pre  => Width <= Max_Pad_Width,
       Post => Zero_Pad'Result'Length >= Width;

   function Pad
     (Value : Long_Long_Integer;
      Width : Positive) return String
     with
       Global => null,
       Pre  => Width <= Max_Pad_Width,
       Post => Pad'Result'Length >= Width;

   function Hex8 (Value : Natural) return String
     with
       Global => null,
       Post => Hex8'Result'Length = 8;

   function Hex10 (Value : Long_Long_Integer) return String
     with
       Global => null,
       Post => Hex10'Result'Length = 10;

   function Hex_Encode (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Natural'Last / 2,
       Post => Hex_Encode'Result'Length = Value'Length * 2;

   function XS_Hash (Value : String) return Interfaces.Unsigned_32
     with Global => null;

   function Natural_Image (Value : Natural) return String
     with
       Global => null,
       Post =>
         Natural_Image'Result'First = 1
         and then Natural_Image'Result'Length <= 16;

   function Uptime_Image (Seconds : Natural) return String
     with Global => null;

end Stabbypossum_Number_Format_Helpers;
