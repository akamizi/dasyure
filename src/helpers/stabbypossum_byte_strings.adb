package body Stabbypossum_Byte_Strings with SPARK_Mode is
   use Ada.Streams;
   function To_String (Data : Stream_Element_Array) return String is
   begin
      return Result : String (1 .. Natural (Data'Length)) := (others => Character'Val (0)) do
         for Offset in 0 .. Natural (Data'Length) - 1 loop
            Result (Offset + 1) := Character'Val (Data (Data'First + Stream_Element_Offset (Offset)));
         end loop;
      end return;
   end To_String;
   function To_Bytes (Data : String) return Stream_Element_Array is
   begin
      return Result : Stream_Element_Array (1 .. Stream_Element_Offset (Data'Length)) := (others => 0) do
         for Offset in 0 .. Data'Length - 1 loop
            Result (Stream_Element_Offset (Offset) + 1) := Character'Pos (Data (Data'First + Offset));
         end loop;
      end return;
   end To_Bytes;
end Stabbypossum_Byte_Strings;
