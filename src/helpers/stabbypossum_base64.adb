package body Stabbypossum_Base64 with SPARK_Mode is
   Alphabet : constant String :=
     "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

   subtype Sextet is Natural range 0 .. 63;
   function Digit (Ch : Character) return Sextet is
   begin
      case Ch is
         when 'A' .. 'Z' => return Character'Pos (Ch) - Character'Pos ('A');
         when 'a' .. 'z' => return Character'Pos (Ch) - Character'Pos ('a') + 26;
         when '0' .. '9' => return Character'Pos (Ch) - Character'Pos ('0') + 52;
         when '+' => return 62;
         when '/' => return 63;
         when others => raise Invalid_Encoding;
      end case;
   end Digit;

   function Encode (Data : String) return String is
      Groups : constant Natural := Data'Length / 3 +
        (if Data'Length mod 3 = 0 then 0 else 1);
   begin
      if Groups > Natural'Last / 4 then
         raise Constraint_Error with "base64 output size overflow";
      end if;
      return Result : String (1 .. Groups * 4) := (others => '=') do
         for Group in 1 .. Groups loop
            declare
               Offset : constant Natural := (Group - 1) * 3;
               Out_Pos : constant Positive := (Group - 1) * 4 + 1;
               Remaining : constant Positive := Data'Length - Offset;
               A : constant Natural := Character'Pos (Data (Data'First + Offset));
               B : constant Natural :=
                 (if Remaining > 1 then Character'Pos (Data (Data'First + Offset + 1)) else 0);
               C : constant Natural :=
                 (if Remaining > 2 then Character'Pos (Data (Data'First + Offset + 2)) else 0);
            begin
               Result (Out_Pos) := Alphabet (A / 4 + 1);
               Result (Out_Pos + 1) := Alphabet ((A mod 4) * 16 + B / 16 + 1);
               if Remaining > 1 then
                  Result (Out_Pos + 2) := Alphabet ((B mod 16) * 4 + C / 64 + 1);
               end if;
               if Remaining > 2 then
                  Result (Out_Pos + 3) := Alphabet (C mod 64 + 1);
               end if;
            end;
         end loop;
      end return;
   end Encode;
   function Encode (Data : Ada.Streams.Stream_Element_Array) return String is
     (Encode (Stabbypossum_Byte_Strings.To_String (Data)));

   function Decode_Compatible (Data : String) return String is
      Used, Padding : Natural := 0;
   begin
      if Data'Length > Natural'Last - 3 then
         raise Constraint_Error with "base64 normalization size overflow";
      end if;
      declare
         Normalized : String (1 .. Data'Length + 3) := (others => 'A');
      begin
         for Offset in 0 .. Data'Length - 1 loop
            declare
               Ch : constant Character := Data (Data'First + Offset);
            begin
               if Ch in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '+' | '/' | '-' | '_' | '=' then
                  Used := Used + 1;
                  Normalized (Used) :=
                    (case Ch is when '-' => '+', when '_' => '/',
                     when '=' => 'A', when others => Ch);
                  if Ch = '=' then
                     Padding := Padding + 1;
                  end if;
               end if;
            end;
            pragma Loop_Invariant (Used <= Offset + 1);
            pragma Loop_Invariant (Padding <= Used);
            pragma Loop_Invariant (for all Ch of Normalized => Ch /= '=');
         end loop;
         declare
            Tail : constant Natural := Used mod 4;
            Wire_Length : constant Natural := Used + (if Tail = 0 then 0 else 4 - Tail);
            Byte_Count : constant Natural := (Used / 4) * 3 +
              (if Tail = 0 then 0 elsif Tail = 3 then 2 else 1);
         begin
            if Padding > Byte_Count then
               raise Invalid_Encoding;
            end if;
            declare
               Decoded : constant String := Decode (Normalized (1 .. Wire_Length));
            begin
               return Decoded (1 .. Byte_Count - Padding);
            end;
         end;
      end;
   end Decode_Compatible;

   function Decode (Data : String) return String is
      Padding : Natural := 0;
   begin
      if Data'Length = 0 then
         return "";
      elsif Data'Length mod 4 /= 0 then
         raise Invalid_Encoding;
      end if;
      if Data (Data'Last) = '=' then
         Padding := 1;
         if Data (Data'Last - 1) = '=' then
            Padding := 2;
         end if;
      end if;
      declare
         Size : constant Natural := (Data'Length / 4) * 3 - Padding;
      begin
      return Result : String (1 .. Size) := [others => Character'Val (0)] do
         for Group in 1 .. Data'Length / 4 loop
            declare
               Pos : constant Positive := Data'First + (Group - 1) * 4;
               Out_Pos : constant Positive := (Group - 1) * 3 + 1;
               Last : constant Boolean := Group = Data'Length / 4;
               A : constant Natural := Digit (Data (Pos));
               B : constant Natural := Digit (Data (Pos + 1));
               C : constant Natural :=
                 (if Last and then Padding = 2 then 0 else Digit (Data (Pos + 2)));
               D : constant Natural :=
                 (if Last and then Padding > 0 then 0 else Digit (Data (Pos + 3)));
            begin
               if Last and then
                 ((Padding = 2 and then B mod 16 /= 0)
                  or else (Padding = 1 and then C mod 4 /= 0))
               then
                  raise Invalid_Encoding;
               end if;
               Result (Out_Pos) := Character'Val (A * 4 + B / 16);
               if not Last or else Padding < 2 then
                  Result (Out_Pos + 1) := Character'Val ((B mod 16) * 16 + C / 4);
               end if;
               if not Last or else Padding = 0 then
                  Result (Out_Pos + 2) := Character'Val ((C mod 4) * 64 + D);
               end if;
            end;
         end loop;
      end return;
      end;
   end Decode;
end Stabbypossum_Base64;
