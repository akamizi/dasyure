package body Stabbypossum_Password_Hash_Helpers
  with SPARK_Mode
is
   function Combined
     (Nonce    : String;
      UID      : String;
      Password : String) return String
   is
   begin
      return Nonce & ":" & UID & ":" & Password;
   end Combined;

   function Formatted
     (Nonce  : String;
      Digest : String) return String
   is
   begin
      return Nonce & ":" & Digest;
   end Formatted;

   function Constant_Time_Equal (A, B : String) return Boolean is
      Diff : Natural := 0;
   begin
      if A'Length /= B'Length then
         return False;
      elsif A'Length = 0 then
         return True;
      end if;

      for I in 0 .. A'Length - 1 loop
         if A (A'First + I) /= B (B'First + I) then
            Diff := Diff + 1;
         end if;

         pragma Loop_Invariant (Diff <= I + 1);
         pragma Loop_Invariant
           ((Diff = 0)
            = (A (A'First .. A'First + I) = B (B'First .. B'First + I)));
      end loop;

      return Diff = 0;
   end Constant_Time_Equal;

end Stabbypossum_Password_Hash_Helpers;
