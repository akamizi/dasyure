package body Stabbypossum_Account_Import_Helpers
  with SPARK_Mode
is

   function Trimmed (Value : String) return String is
      First : Integer := Value'First;
      Last  : Integer := Value'Last;
   begin
      while First <= Last and then Is_Blank (Value (First)) loop
         pragma Loop_Invariant (First in Value'First .. Last);
         First := First + 1;
      end loop;
      while Last >= First and then Is_Blank (Value (Last)) loop
         pragma Loop_Invariant (Last in First .. Value'Last);
         Last := Last - 1;
      end loop;
      return Value (First .. Last);
   end Trimmed;

   function Field (Line : String; Number : Positive) return String is
      Current : Positive := 1;
      First   : Integer := Line'First;
   begin
      for I in Line'Range loop
         pragma Loop_Invariant (First in Line'First .. I);
         if Line (I) = ',' then
            if Current = Number then
               return Trimmed (Line (First .. I - 1));
            elsif Current = Positive'Last then
               return "";
            end if;
            Current := Current + 1;
            First := I + 1;
         end if;
      end loop;
      if Current = Number and then First <= Line'Last then
         return Trimmed (Line (First .. Line'Last));
      end if;
      return "";
   end Field;

   function Host_Separator (Value : String) return Natural is
   begin
      for I in Name_Start (Value) .. Value'Last loop
         if Value (I) = '@' then
            return I;
         end if;
      end loop;
      return 0;
   end Host_Separator;

   function Handle (Value : String) return String is
     (Value (Name_Start (Value) .. Value'Last));

   function Classify (Line : String) return Line_Kind is
   begin
      if Line'Length > Max_Line_Bytes then
         return Invalid_Line;
      end if;
      declare
         First : constant String := Field (Line, 1);
      begin
         if Trimmed (Line)'Length = 0 then
            return Blank_Line;
         elsif First = Header_Field then
            return Header_Line;
         elsif Valid_Account (First) then
            return Account_Line;
         end if;
      end;
      return Invalid_Line;
   end Classify;

end Stabbypossum_Account_Import_Helpers;
