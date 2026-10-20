with Ada.Calendar.Formatting;
with Ada.Directories;

with Stabbypossum_FS;
with Stabbypossum_Queue_Worker_Helpers;

package body Stabbypossum_Queue_Common is
   use type Ada.Calendar.Time;

   function Queue_Seconds_Now return Long_Long_Integer is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (1970, 1, 1, 0.0, Time_Zone => 0);
      Elapsed : constant Duration := Ada.Calendar.Clock - Epoch;
      Whole   : Long_Long_Integer := Long_Long_Integer (Elapsed);
   begin
      if Duration (Whole) > Elapsed then
         Whole := Whole - 1;
      end if;

      return Whole;
   end Queue_Seconds_Now;

   function Queue_File_Due (Name : String) return Boolean is
   begin
      return Stabbypossum_Queue_Worker_Helpers.Is_Queue_File_Due
        (Name, Queue_Seconds_Now);
   end Queue_File_Due;

   function Read_File (Path : String) return String is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Stabbypossum_FS.Read_Text_File_Under (Root, Path);
   end Read_File;

   function Write_Text_File (Path, Value : String) return Boolean is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Stabbypossum_FS.Write_Text_File_Under (Root, Path, Value);
   end Write_Text_File;


   function JSON_Debug
     (Value : Stabbypossum_JSON.Value;
      Max   : Natural := 512) return String
   is
      Text : constant String := Stabbypossum_JSON.Write (Value);
   begin
      if Text'Length <= Max then
         return Text;
      end if;

      return Text (Text'First .. Text'First + Max - 1) & "...";
   end JSON_Debug;

   function Parse_ISO_UTC (Value : String) return Ada.Calendar.Time is
      Year   : Ada.Calendar.Year_Number;
      Month  : Ada.Calendar.Month_Number;
      Day    : Ada.Calendar.Day_Number;
      Hour   : Ada.Calendar.Formatting.Hour_Number;
      Minute : Ada.Calendar.Formatting.Minute_Number;
      Second : Ada.Calendar.Formatting.Second_Number;
   begin
      if Value'Length < 19 then
         raise Constraint_Error;
      end if;

      Year := Ada.Calendar.Year_Number'Value
        (Value (Value'First .. Value'First + 3));
      Month := Ada.Calendar.Month_Number'Value
        (Value (Value'First + 5 .. Value'First + 6));
      Day := Ada.Calendar.Day_Number'Value
        (Value (Value'First + 8 .. Value'First + 9));
      Hour := Ada.Calendar.Formatting.Hour_Number'Value
        (Value (Value'First + 11 .. Value'First + 12));
      Minute := Ada.Calendar.Formatting.Minute_Number'Value
        (Value (Value'First + 14 .. Value'First + 15));
      Second := Ada.Calendar.Formatting.Second_Number'Value
        (Value (Value'First + 17 .. Value'First + 18));

      return Ada.Calendar.Time_Of
        (Year,
         Month,
         Day,
         Ada.Calendar.Day_Duration (Hour) * 3600.0
         + Ada.Calendar.Day_Duration (Minute) * 60.0
         + Ada.Calendar.Day_Duration (Second));
   end Parse_ISO_UTC;

   function ISO_UTC_Now return String is
      Image : constant String :=
        Ada.Calendar.Formatting.Image
          (Date                  => Ada.Calendar.Clock,
           Include_Time_Fraction => False,
           Time_Zone             => 0);
   begin
      return Image (Image'First .. Image'First + 9)
        & "T"
        & Image (Image'First + 11 .. Image'Last)
        & "Z";
   end ISO_UTC_Now;

   function ISO_UTC_At (Date : Ada.Calendar.Time) return String is
      Image : constant String :=
        Ada.Calendar.Formatting.Image
          (Date                  => Date,
           Include_Time_Fraction => False,
           Time_Zone             => 0);
   begin
      return Image (Image'First .. Image'First + 9)
        & "T"
        & Image (Image'First + 11 .. Image'Last)
        & "Z";
   end ISO_UTC_At;

   function Copy_JSON
     (Value : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value
   is
   begin
      return Value;
   end Copy_JSON;
end Stabbypossum_Queue_Common;
