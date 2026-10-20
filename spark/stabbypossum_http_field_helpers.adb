package body Stabbypossum_HTTP_Field_Helpers with SPARK_Mode is
   function Name_Valid (Name : String) return Boolean is
     (Name'Length > 0 and then
      (for all Ch of Name =>
         Ch in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' |
           '!' | '#' | '$' | '%' | '&' | ''' | '*' | '+' | '-' |
           '.' | '^' | '_' | '`' | '|' | '~'));
   function Value_Valid (Value : String) return Boolean is
     (for all Ch of Value =>
        Ch = ASCII.HT or else Ch in ' ' .. '~' or else Character'Pos (Ch) >= 128);
   function Wire_Size (Bytes, Fields : Natural) return Natural is
   begin
      if Fields > (Natural'Last - 2) / 4
        or else Bytes > Natural'Last - 2 - Fields * 4
      then
         return Natural'Last;
      end if;
      return Bytes + Fields * 4 + 2;
   end Wire_Size;
   function Fits
     (Used, Name_Bytes, Value_Bytes, Limit : Natural) return Boolean is
     (Used <= Limit
      and then Name_Bytes <= Limit - Used
      and then Value_Bytes <= Limit - Used - Name_Bytes);
end Stabbypossum_HTTP_Field_Helpers;
