package Stabbypossum_JSON_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type JSON_Check_Status is
     (JSON_OK,
      JSON_Parse_Failed,
      JSON_Not_Object);

   type JSON_Check_Result is record
      Status : JSON_Check_Status;
   end record;

   function JSON_Accepted (Result : JSON_Check_Result) return Boolean
     with
       Global => null,
       Post => JSON_Accepted'Result = (Result.Status = JSON_OK);

   function Is_JSON_Preserved_Character (Ch : Character) return Boolean
     with
       Global => null,
       Post =>
         Is_JSON_Preserved_Character'Result =
           (Character'Pos (Ch) >= 32);

   function Is_JSON_Sanitized_Character (Ch : Character) return Boolean
     with
       Global => null,
       Post =>
         Is_JSON_Sanitized_Character'Result =
           (Character'Pos (Ch) in 32 .. 126);

   function Needs_JSON_Escape (Ch : Character) return Boolean
     with
       Global => null,
       Post =>
         Needs_JSON_Escape'Result =
           (Ch = '\'
            or else Ch = '"'
            or else Ch = ASCII.BS
            or else Ch = ASCII.FF
            or else Ch = ASCII.LF
            or else Ch = ASCII.CR
            or else Ch = ASCII.HT);

   function JSON_Escape_Code (Ch : Character) return Character
     with
       Global => null,
       Pre => Needs_JSON_Escape (Ch),
       Post =>
         (if Ch = '\' then JSON_Escape_Code'Result = '\')
         and then (if Ch = '"' then JSON_Escape_Code'Result = '"')
         and then (if Ch = ASCII.BS then JSON_Escape_Code'Result = 'b')
         and then (if Ch = ASCII.FF then JSON_Escape_Code'Result = 'f')
         and then (if Ch = ASCII.LF then JSON_Escape_Code'Result = 'n')
         and then (if Ch = ASCII.CR then JSON_Escape_Code'Result = 'r')
         and then (if Ch = ASCII.HT then JSON_Escape_Code'Result = 't');

   function JSON_Escaped_Character (Ch : Character) return String
     with
       Global => null,
       Post =>
         (if Needs_JSON_Escape (Ch) then
            JSON_Escaped_Character'Result'Length = 2
          elsif not Is_JSON_Preserved_Character (Ch) then
            JSON_Escaped_Character'Result'Length = 0
          else
            JSON_Escaped_Character'Result'Length = 1);

   function JSON_Escape (Value : String) return String
     with
       Global => null,
       Pre => Value'Length <= 8_192,
       Post =>
         JSON_Escape'Result'Length <= Value'Length * 2;

   function JSON_Sanitize (Value : String) return String
     with
       Global => null,
       Pre => Value'Length <= 8_192,
       Post =>
         JSON_Sanitize'Result'Length <= Value'Length;

   function JSON_String (Value : String) return String
     with
       Global => null,
       Pre => Value'Length <= 8_192,
       Post =>
         JSON_String'Result'Length >= 2
         and then JSON_String'Result'Length <= Value'Length * 2 + 2;
end Stabbypossum_JSON_Helpers;
