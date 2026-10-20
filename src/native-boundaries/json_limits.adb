package body JSON_Limits with SPARK_Mode is
   function Fits (Used, Amount, Capacity : Natural) return Boolean is
     (Used <= Capacity and then Amount <= Capacity - Used);

   function Check (Input : String) return Check_Result is
      Depth : Natural range 0 .. Max_Depth := 0;
      Quoted : Boolean := False;
      Escaped : Boolean := False;
   begin
      if Input'Length > Max_Input then
         return Input_Too_Large;
      end if;
      for Ch of Input loop
         if Quoted then
            if Escaped then
               Escaped := False;
            elsif Ch = '\' then
               Escaped := True;
            elsif Ch = '"' then
               Quoted := False;
            end if;
         elsif Ch = '"' then
            Quoted := True;
         elsif Ch in '{' | '[' then
            if Depth = Max_Depth then
               return Nesting_Too_Deep;
            end if;
            Depth := Depth + 1;
         elsif Ch in '}' | ']' and then Depth > 0 then
            Depth := Depth - 1;
         end if;
      end loop;
      --  This is a resource preflight, not a JSON syntax validator.
      return Accepted;
   end Check;
end JSON_Limits;
