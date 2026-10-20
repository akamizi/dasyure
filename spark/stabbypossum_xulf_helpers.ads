package Stabbypossum_XULF_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Field (Name, Value : String) return String
     with
       Global => null,
       Pre =>
         Name'Length <= 8_192
         and then Value'Length <= 8_192
         and then Name'Length + Value'Length <= 16_000,
       Post => Field'Result'Length >= 4;

   function Field (Name : String; Value : Integer) return String
     with
       Global => null,
       Pre =>
         Name'Length <= 8_192
         and then Name'Length + Integer'Image (Value)'Length <= 16_000,
       Post => Field'Result'Length >= 3;

   --  Masked never reveals any character of Value.  It always returns a
   --  fixed-length run of asterisks so that neither the plaintext content
   --  nor its length can be recovered from the logged output.
   function Masked (Value : String) return String
     with
       Global => null,
       Pre => Value'Length <= 8_192,
       Post =>
         Masked'Result'Length = 8
         and then (for all I in Masked'Result'Range => Masked'Result (I) = '*');

   function Has_Field (Extra, Name : String) return Boolean
     with
       Global => null,
       Pre => Extra'Length <= 16_000 and then Name'Length <= 8_192;

   function Has_All_Fields (Extra, Required : String) return Boolean
     with
       Global => null,
       Pre => Extra'Length <= 16_000 and then Required'Length <= 16_000;

   function XULF_Line
     (Level     : String;
      Timestamp : String;
      Context   : String;
      Info      : String;
      Reason    : String;
      Path      : String;
      Line      : Natural;
     Extra     : String := "") return String
     with
       Global => null,
       Pre =>
         Level'Length <= 8_192
         and then Timestamp'Length <= 8_192
         and then Context'Length <= 8_192
         and then Info'Length <= 8_192
         and then Reason'Length <= 8_192
         and then Path'Length <= 8_192
         and then Extra'Length <= 16_000
         and then Line <= Integer'Last
         and then Natural'Image (Line)'Length <= 64
         and then
           Level'Length
           + Timestamp'Length
           + Context'Length
           + Info'Length
           + Reason'Length
           + Path'Length
           + Extra'Length <= 64_000,
       Post => XULF_Line'Result'Length > 0;
end Stabbypossum_XULF_Helpers;
