with Ada.Streams;
with Stabbypossum_Byte_Strings;
package Stabbypossum_Base64 with Pure, SPARK_Mode is
   -- Canonical, padded standard alphabet. No whitespace, URL alphabet or
   -- nonzero padding bits are accepted by Decode. Bytes are not text-decoded.
   Invalid_Encoding : exception;
   function Encode (Data : String) return String;
   function Encode (Data : Ada.Streams.Stream_Element_Array) return String
     with Pre => Stabbypossum_Byte_Strings.Fits_String (Data);
   function Decode (Data : String) return String
     with Post => Decode'Result'First = 1 and then
       (if Data'Length mod 4 = 0 and then (for all Ch of Data => Ch /= '=')
        then Decode'Result'Length = (Data'Length / 4) * 3);
   -- Compatibility for existing HTTP signature verification only: accepts
   -- the old decoder's URL alphabet, ignored characters, absent padding and
   -- nonzero trailing bits. Durable data/cursors must keep using Decode.
   function Decode_Compatible (Data : String) return String;
end Stabbypossum_Base64;
