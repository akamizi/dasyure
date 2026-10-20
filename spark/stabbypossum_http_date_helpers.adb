with Ada.Calendar;
with Ada.Calendar.Formatting;

with Stabbypossum_HTTP_Date_Format_Helpers;

package body Stabbypossum_HTTP_Date_Helpers is
   function HTTP_Date return String is
      use Ada.Calendar;
      use Ada.Calendar.Formatting;

      Now_Time : constant Time := Clock;
      Now      : constant String :=
        Image
          (Date                  => Now_Time,
           Include_Time_Fraction => False,
           Time_Zone             => 0);
      Year  : constant Year_Number :=
        Year_Number'Value (Now (Now'First .. Now'First + 3));
      Month : constant Month_Number :=
        Month_Number'Value (Now (Now'First + 5 .. Now'First + 6));
      Day   : constant Day_Number :=
        Day_Number'Value (Now (Now'First + 8 .. Now'First + 9));

   begin
      return Stabbypossum_HTTP_Date_Format_Helpers.HTTP_Date
        (Weekday => Day_Name'Pos (Day_Of_Week (Now_Time)),
         Year    => Natural (Year),
         Month   => Natural (Month),
         Day     => Natural (Day),
         Hour    => Natural'Value
           (Now (Now'First + 11 .. Now'First + 12)),
         Minute  => Natural'Value
           (Now (Now'First + 14 .. Now'First + 15)),
         Second  => Natural'Value
           (Now (Now'First + 17 .. Now'First + 18)));
   end HTTP_Date;
end Stabbypossum_HTTP_Date_Helpers;
