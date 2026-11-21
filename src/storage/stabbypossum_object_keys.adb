with GNAT.MD5;

package body Stabbypossum_Object_Keys is

   function From_Hex (Hex : String; Key : out Object_Key) return Boolean is
      function Nibble (C : Character) return Integer is
        (case C is
            when '0' .. '9' => Character'Pos (C) - Character'Pos ('0'),
            when 'a' .. 'f' => Character'Pos (C) - Character'Pos ('a') + 10,
            when others => -1);
   begin
      Key := [others => 0];
      if Hex'Length /= 2 * Object_Key'Length then
         return False;
      end if;
      for I in Key'Range loop
         declare
            High : constant Integer := Nibble (Hex (Hex'First + 2 * (I - 1)));
            Low  : constant Integer := Nibble (Hex (Hex'First + 2 * (I - 1) + 1));
         begin
            if High < 0 or else Low < 0 then
               return False;
            end if;
            Key (I) := Interfaces.Unsigned_8 (High * 16 + Low);
         end;
      end loop;
      return True;
   end From_Hex;

   function Of_Identity (Identity : String) return Object_Key is
      Key : Object_Key;
   begin
      if not From_Hex (GNAT.MD5.Digest (Identity), Key) then
         raise Program_Error with "an MD5 digest that is not 32 hex digits";
      end if;
      return Key;
   end Of_Identity;

   function Contains (Keys : Key_Vectors.Vector; Key : Object_Key)
     return Boolean
   is
      Low  : Natural := 1;
      High : Natural := Natural (Keys.Length);
   begin
      while Low <= High loop
         declare
            Middle : constant Positive := Low + (High - Low) / 2;
            Probe  : constant Object_Key := Keys (Middle);
         begin
            if Probe = Key then
               return True;
            elsif Probe < Key then
               Low := Middle + 1;
            else
               High := Middle - 1;
            end if;
         end;
      end loop;
      return False;
   end Contains;
end Stabbypossum_Object_Keys;
