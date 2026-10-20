package Stabbypossum_HTTP_Date_Format_Helpers
  with SPARK_Mode
is
   pragma Pure;

   subtype Weekday_Number is Natural range 0 .. 6;
   subtype Year_Number is Natural range 1_900 .. 9_999;
   subtype Month_Number is Natural range 1 .. 12;
   subtype Day_Number is Natural range 1 .. 31;
   subtype Hour_Number is Natural range 0 .. 23;
   subtype Minute_Number is Natural range 0 .. 59;
   subtype Second_Number is Natural range 0 .. 59;

   function HTTP_Date
     (Weekday : Weekday_Number;
      Year    : Year_Number;
      Month   : Month_Number;
      Day     : Day_Number;
      Hour    : Hour_Number;
      Minute  : Minute_Number;
      Second  : Second_Number) return String
   with
     Global => null,
     Post =>
       HTTP_Date'Result'Length = 29
       and then HTTP_Date'Result (HTTP_Date'Result'First + 3) = ','
       and then HTTP_Date'Result
         (HTTP_Date'Result'Last - 2 .. HTTP_Date'Result'Last) = "GMT";

   -- Inverse of HTTP_Date: accepts only the exact fixed-width RFC 1123
   -- layout HTTP_Date itself produces ("Www, dd Mmm yyyy hh:mm:ss GMT").
   -- On success, Year/Month/Day/Hour/Minute/Second are set and Success is
   -- True; on any shape/range mismatch Success is False and the other out
   -- parameters are left at 0 -- either the caller gets exactly the fields
   -- a well-formed header carries, or a controlled rejection, never a
   -- partial/best-effort parse. A procedure, not a function, because SPARK
   -- does not allow "out" parameters on functions.
   procedure Parse_HTTP_Date
     (Value   : String;
      Year    : out Natural;
      Month   : out Natural;
      Day     : out Natural;
      Hour    : out Natural;
      Minute  : out Natural;
      Second  : out Natural;
      Success : out Boolean)
   with
     Global => null,
     Post =>
       (if not Success then
          Year = 0 and then Month = 0 and then Day = 0
          and then Hour = 0 and then Minute = 0 and then Second = 0
        else
          Year in Year_Number and then Month in Month_Number
          and then Day in Day_Number and then Hour in Hour_Number
          and then Minute in Minute_Number and then Second in Second_Number);
end Stabbypossum_HTTP_Date_Format_Helpers;
