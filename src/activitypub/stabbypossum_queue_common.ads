with Ada.Calendar;
with Stabbypossum_JSON;

package Stabbypossum_Queue_Common is
   function Queue_Seconds_Now return Long_Long_Integer;
   function Queue_File_Due (Name : String) return Boolean;

   function Read_File (Path : String) return String;
   function Write_Text_File (Path, Value : String) return Boolean;

   function String_Field
     (Object  : Stabbypossum_JSON.Value;
      Name    : String;
      Default : String := "") return String renames Stabbypossum_JSON.String_Field;

   function Natural_Field
     (Object  : Stabbypossum_JSON.Value;
      Name    : String;
      Default : Natural := 0) return Natural renames Stabbypossum_JSON.Natural_Field;

   function Object_Field
     (Object : Stabbypossum_JSON.Value;
      Name   : String) return Stabbypossum_JSON.Value renames Stabbypossum_JSON.Optional_Field;

   function Boolean_Field
     (Object  : Stabbypossum_JSON.Value;
      Name    : String;
      Default : Boolean := False) return Boolean renames Stabbypossum_JSON.Boolean_Field;

   function JSON_Debug
     (Value : Stabbypossum_JSON.Value;
      Max   : Natural := 512) return String;

   function Parse_ISO_UTC (Value : String) return Ada.Calendar.Time;
   function ISO_UTC_Now return String;
   function ISO_UTC_At (Date : Ada.Calendar.Time) return String;

   function Copy_JSON
     (Value : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;
end Stabbypossum_Queue_Common;
