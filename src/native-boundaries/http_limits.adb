package body HTTP_Limits with SPARK_Mode is
   function Host_OK (Value : String) return Boolean is
     (Value'Length in 1 .. 253 and then
      (for all Ch of Value => Ch in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '.'));
   function Target_OK (Value : String) return Boolean is
     (Value'Length in 1 .. 4_096 and then Value (Value'First) = '/'
      and then (for all Ch of Value => Ch in '!' .. '~' and then Ch not in '#' | '\'));
   function Field_OK (Value : String) return Boolean is
     (Value'Length in 1 .. 128 and then
      (for all Ch of Value => Ch in ' ' .. '~'));
   function Fits (Used, Added, Capacity : Natural) return Boolean is
     (Used <= Capacity and then Added <= Capacity - Used);
end HTTP_Limits;
