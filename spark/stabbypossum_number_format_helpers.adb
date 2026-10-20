package body Stabbypossum_Number_Format_Helpers
  with SPARK_Mode
is
   use type Interfaces.Unsigned_32;

   -- Long_Long_Integer'Image yields at most one leading space (for
   -- non-negative values) and never a trailing space, so stripping a single
   -- possible leading space is exactly equivalent to Ada.Strings.Fixed.Trim
   -- on this specific input domain. Ada.Strings.Fixed is not itself a Pure
   -- unit, so it cannot be witheded from this pragma Pure package.
   function Strip_Leading_Space (S : String) return String
     with
       Global => null,
       Pre  => S'First = 1 and then S'Length <= 64,
       Post => Strip_Leading_Space'Result'Length <= S'Length
   is
   begin
      if S'Length > 0 and then S (S'First) = ' ' then
         return S (S'First + 1 .. S'Last);
      end if;

      return S;
   end Strip_Leading_Space;

   function Zero_Pad
     (Value : Long_Long_Integer;
      Width : Positive) return String
   is
      Image  : constant String :=
        Strip_Leading_Space (Long_Long_Integer'Image (Value));
      Result : String (1 .. Width) := (others => '0');
   begin
      if Image'Length >= Width then
         return Image;
      end if;

      Result (Width - Image'Length + 1 .. Width) := Image;
      return Result;
   end Zero_Pad;

   function Pad
     (Value : Long_Long_Integer;
      Width : Positive) return String
   is
      Raw : constant String :=
        Strip_Leading_Space (Long_Long_Integer'Image (Value));
      Result : String (1 .. Natural'Max (Width, Raw'Length)) :=
        (others => '0');
   begin
      Result (Result'Last - Raw'Length + 1 .. Result'Last) := Raw;
      return Result;
   end Pad;

   function Hex8 (Value : Natural) return String is
      Hex    : constant String := "0123456789abcdef";
      Result : String (1 .. 8);
      Work   : Natural := Value;
   begin
      for Index in reverse Result'Range loop
         Result (Index) := Hex ((Work mod 16) + 1);
         Work := Work / 16;
      end loop;

      return Result;
   end Hex8;

   function Hex10 (Value : Long_Long_Integer) return String is
      Hex    : constant String := "0123456789abcdef";
      Result : String (1 .. 10);
      Work   : Long_Long_Integer := Value;
   begin
      if Work < 0 then
         Work := 0;
      end if;

      for Index in reverse Result'Range loop
         Result (Index) := Hex (Natural (Work mod 16) + 1);
         Work := Work / 16;
      end loop;

      return Result;
   end Hex10;

   function Hex_Encode (Value : String) return String is
      Hex    : constant String := "0123456789abcdef";
      Result : String (1 .. Value'Length * 2) := (others => '0');
      Pos    : Positive := 1;
   begin
      for I in Value'Range loop
         declare
            Octet : constant Natural := Character'Pos (Value (I));
         begin
            Result (Pos) := Hex ((Octet / 16) + 1);
            Result (Pos + 1) := Hex ((Octet mod 16) + 1);
            Pos := Pos + 2;
         end;

         pragma Loop_Invariant (Pos = (I - Value'First + 1) * 2 + 1);
      end loop;

      return Result;
   end Hex_Encode;

   function XS_Hash (Value : String) return Interfaces.Unsigned_32 is
      Hash : Interfaces.Unsigned_32 := 16#666#;
   begin
      for Ch of Value loop
         Hash := Hash xor Interfaces.Unsigned_32 (Character'Pos (Ch));
         Hash := Hash * Interfaces.Unsigned_32 (111_111_111);
      end loop;

      return Hash xor Interfaces.Shift_Right (Hash, 16);
   end XS_Hash;

   function Natural_Image (Value : Natural) return String is
      Raw    : constant String := Strip_Leading_Space (Natural'Image (Value));
      Result : constant String (1 .. Raw'Length) := Raw;
   begin
      return Result;
   end Natural_Image;

   function Uptime_Image (Seconds : Natural) return String is
   begin
      if Seconds < 60 then
         return Natural_Image (Seconds) & " seconds";
      elsif Seconds < 3_600 then
         return Natural_Image (Seconds / 60) & " minutes";
      elsif Seconds < 86_400 then
         return Natural_Image (Seconds / 3_600) & " hours";
      else
         return Natural_Image (Seconds / 86_400) & " days";
      end if;
   end Uptime_Image;

end Stabbypossum_Number_Format_Helpers;
