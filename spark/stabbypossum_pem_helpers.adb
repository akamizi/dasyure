with Stabbypossum_String_Helpers;

package body Stabbypossum_PEM_Helpers
  with SPARK_Mode
is
   Public_Prefix  : constant String := Public_Key_Header & ASCII.LF;
   Public_Suffix  : constant String := ASCII.LF & Public_Key_Footer & ASCII.LF;
   Private_Prefix : constant String := Private_Key_Header & ASCII.LF;
   Private_Suffix : constant String := ASCII.LF & Private_Key_Footer & ASCII.LF;

   function PEM_Accepted (Result : PEM_Check_Result) return Boolean is
   begin
      return Result.Status = PEM_OK;
   end PEM_Accepted;

   function Is_Base64_Character (Ch : Character) return Boolean is
   begin
      return Ch in 'A' .. 'Z'
        or else Ch in 'a' .. 'z'
        or else Ch in '0' .. '9'
        or else Ch = '+'
        or else Ch = '/'
        or else Ch = '=';
   end Is_Base64_Character;

   function PEM_Status
     (Value, Prefix, Suffix : String) return PEM_Check_Result;

   function PEM_Status
     (Value, Prefix, Suffix : String) return PEM_Check_Result
   is
      Body_Chars : Natural := 0;
   begin
      if Value'Length > Max_PEM_Length then
         return (Status => PEM_Too_Long);
      end if;

      if not Stabbypossum_String_Helpers.Starts_With (Value, Prefix) then
         return (Status => PEM_Missing_Header);
      end if;

      if not Stabbypossum_String_Helpers.Ends_With (Value, Suffix) then
         return (Status => PEM_Missing_Footer);
      end if;

      if Value'Length <= Prefix'Length + Suffix'Length then
         return (Status => PEM_Bad_Body);
      end if;

      declare
         Body_First : constant Positive := Value'First + Prefix'Length;
         Body_Last  : constant Natural :=
           Value'Last - Suffix'Length;
      begin
         for Index in Body_First .. Body_Last loop
            pragma Loop_Invariant (Body_Chars <= Index - Body_First);

            if Is_Base64_Character (Value (Index)) then
               Body_Chars := Body_Chars + 1;
            elsif Value (Index) /= ASCII.LF then
               return (Status => PEM_Bad_Body);
            end if;
         end loop;
      end;

      if Body_Chars = 0 then
         return (Status => PEM_Bad_Body);
      end if;

      return (Status => PEM_OK);
   end PEM_Status;

   function Public_Key_PEM_Status (Value : String) return PEM_Check_Result is
   begin
      return PEM_Status (Value, Public_Prefix, Public_Suffix);
   end Public_Key_PEM_Status;

   function Private_Key_PEM_Status (Value : String) return PEM_Check_Result is
   begin
      return PEM_Status (Value, Private_Prefix, Private_Suffix);
   end Private_Key_PEM_Status;
end Stabbypossum_PEM_Helpers;
