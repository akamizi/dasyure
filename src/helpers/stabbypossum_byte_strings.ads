with Ada.Streams;
package Stabbypossum_Byte_Strings with Pure, SPARK_Mode is
   use type Ada.Streams.Stream_Element_Offset;
   -- Compare bounds without evaluating a potentially overflowing signed Length.
   function Fits_String (Data : Ada.Streams.Stream_Element_Array) return Boolean is
     (Data'First > Ada.Streams.Stream_Element_Offset'Last -
        Ada.Streams.Stream_Element_Offset (Natural'Last - 1)
      or else Data'Last <= Data'First +
        Ada.Streams.Stream_Element_Offset (Natural'Last - 1));
   function To_String (Data : Ada.Streams.Stream_Element_Array) return String
     with Pre => Fits_String (Data),
       Post => To_String'Result'Length = Data'Length;
   function To_Bytes (Data : String) return Ada.Streams.Stream_Element_Array
     with Post => To_Bytes'Result'Length = Data'Length;
end Stabbypossum_Byte_Strings;
