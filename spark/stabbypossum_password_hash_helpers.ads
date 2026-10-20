package Stabbypossum_Password_Hash_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Part_Length : constant Natural := 4_096;

   function Combined
     (Nonce    : String;
      UID      : String;
      Password : String) return String
     with
       Global => null,
       Pre    =>
         Nonce'First = 1
         and then Nonce'Length <= Max_Part_Length
         and then UID'Length <= Max_Part_Length
         and then Password'Length <= Max_Part_Length,
       Post   => Combined'Result = Nonce & ":" & UID & ":" & Password;

   function Formatted
     (Nonce  : String;
      Digest : String) return String
     with
       Global => null,
       Pre    =>
         Nonce'First = 1
         and then Nonce'Length <= Max_Part_Length
         and then Digest'Length <= Max_Part_Length,
       Post   => Formatted'Result = Nonce & ":" & Digest;

   -- Compares the full length of both strings regardless of where the
   -- first difference falls, unlike a plain "=" which short-circuits on
   -- the first mismatched character. A length mismatch still returns
   -- immediately (the length of a fixed-format password hash is not
   -- itself secret) but every same-length comparison does the same amount
   -- of work, closing the timing side-channel a login endpoint would
   -- otherwise expose one guessed character at a time.
   function Constant_Time_Equal (A, B : String) return Boolean
     with
       Global => null,
       Pre    =>
         A'Length <= Max_Part_Length and then B'Length <= Max_Part_Length,
       Post   => Constant_Time_Equal'Result = (A = B);

end Stabbypossum_Password_Hash_Helpers;
