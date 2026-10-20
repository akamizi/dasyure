package body Stabbypossum_JSON_Helpers
  with SPARK_Mode
is
   function JSON_Accepted (Result : JSON_Check_Result) return Boolean is
   begin
      return Result.Status = JSON_OK;
   end JSON_Accepted;

   function Is_JSON_Preserved_Character (Ch : Character) return Boolean is
   begin
      return Character'Pos (Ch) >= 32;
   end Is_JSON_Preserved_Character;

   function Is_JSON_Sanitized_Character (Ch : Character) return Boolean is
   begin
      return Character'Pos (Ch) in 32 .. 126;
   end Is_JSON_Sanitized_Character;

   function Needs_JSON_Escape (Ch : Character) return Boolean is
   begin
      return Ch = '\'
        or else Ch = '"'
        or else Ch = ASCII.BS
        or else Ch = ASCII.FF
        or else Ch = ASCII.LF
        or else Ch = ASCII.CR
        or else Ch = ASCII.HT;
   end Needs_JSON_Escape;

   function JSON_Escape_Code (Ch : Character) return Character is
   begin
      case Ch is
         when '\' =>
            return '\';
         when '"' =>
            return '"';
         when ASCII.BS =>
            return 'b';
         when ASCII.FF =>
            return 'f';
         when ASCII.LF =>
            return 'n';
         when ASCII.CR =>
            return 'r';
         when ASCII.HT =>
            return 't';
         when others =>
            return ASCII.NUL;
      end case;
   end JSON_Escape_Code;

   function JSON_Escaped_Character (Ch : Character) return String is
   begin
      if Needs_JSON_Escape (Ch) then
         return '\' & JSON_Escape_Code (Ch);
      end if;

      if not Is_JSON_Preserved_Character (Ch) then
         return "";
      end if;

      return "" & Ch;
   end JSON_Escaped_Character;

   function JSON_Escape (Value : String) return String is
   begin
      if Value'Length = 0 then
         return "";
      end if;

      declare
         Buffer : String (1 .. Value'Length * 2) := (others => ASCII.NUL);
         Last   : Natural := 0;
      begin
         for Index in Value'Range loop
            pragma Loop_Invariant
              (Last <= (Index - Value'First) * 2);
            pragma Loop_Invariant (Last <= Buffer'Last - 2);

            if Needs_JSON_Escape (Value (Index)) then
               Last := Last + 1;
               Buffer (Last) := '\';
               Last := Last + 1;
               Buffer (Last) := JSON_Escape_Code (Value (Index));
            elsif Is_JSON_Preserved_Character (Value (Index)) then
               Last := Last + 1;
               Buffer (Last) := Value (Index);
            end if;
         end loop;

         return Buffer (1 .. Last);
      end;
   end JSON_Escape;

   function JSON_Sanitize (Value : String) return String is
   begin
      if Value'Length = 0 then
         return "";
      end if;

      declare
         Buffer : String (1 .. Value'Length) := (others => ASCII.NUL);
         Last   : Natural := 0;
      begin
         for Index in Value'Range loop
            pragma Loop_Invariant (Last <= Index - Value'First);
            pragma Loop_Invariant (Last <= Buffer'Last);

            if Is_JSON_Sanitized_Character (Value (Index)) then
               Last := Last + 1;
               Buffer (Last) := Value (Index);
            end if;
         end loop;

         return Buffer (1 .. Last);
      end;
   end JSON_Sanitize;

   function JSON_String (Value : String) return String is
   begin
      return """" & JSON_Escape (Value) & """";
   end JSON_String;
end Stabbypossum_JSON_Helpers;
