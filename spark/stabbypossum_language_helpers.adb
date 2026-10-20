package body Stabbypossum_Language_Helpers
  with SPARK_Mode
is
   function Is_Separator (Value : Character) return Boolean is
     (Value = ' '
      or else Value = Character'Val (9)
      or else Value = ','
      or else Value = ';');

   function Lower_ASCII (Value : Character) return Character is
     (if Value in 'A' .. 'Z'
      then Character'Val
        (Character'Pos (Value) - Character'Pos ('A') + Character'Pos ('a'))
      else Value);

   function Language_Code
     (Explicit_Language : String;
      Default_Languages : String) return String
   is
      Candidate : constant String :=
        (if Explicit_Language /= ""
         then Explicit_Language
         else Default_Languages);
      First : Integer := Candidate'First;
   begin
      if Candidate = "" then
         return "";
      end if;

      while Is_Separator (Candidate (First)) loop
         exit when First = Candidate'Last;
         First := First + 1;
         pragma Loop_Invariant (First in Candidate'Range);
      end loop;

      if Is_Separator (Candidate (First)) or else First = Candidate'Last then
         return "";
      end if;

      declare
         First_Char  : constant Character := Lower_ASCII (Candidate (First));
         Second_Char : constant Character :=
           Lower_ASCII (Candidate (First + 1));
      begin
         if First_Char in 'a' .. 'z' and then Second_Char in 'a' .. 'z' then
            return "" & First_Char & Second_Char;
         end if;
      end;

      return "";
   end Language_Code;
end Stabbypossum_Language_Helpers;
