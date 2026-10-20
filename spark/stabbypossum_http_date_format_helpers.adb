package body Stabbypossum_HTTP_Date_Format_Helpers
  with SPARK_Mode
is
   function Digit (Value : Natural) return Character
   with Pre => Value <= 9;

   function Digit (Value : Natural) return Character is
   begin
      return Character'Val (Character'Pos ('0') + Value);
   end Digit;

   function Weekday_Name (Value : Weekday_Number) return String
   with Post => Weekday_Name'Result'Length = 3;

   function Weekday_Name (Value : Weekday_Number) return String is
   begin
      case Value is
         when 0 => return "Mon";
         when 1 => return "Tue";
         when 2 => return "Wed";
         when 3 => return "Thu";
         when 4 => return "Fri";
         when 5 => return "Sat";
         when 6 => return "Sun";
      end case;
   end Weekday_Name;

   function Month_Name (Value : Month_Number) return String
   with Post => Month_Name'Result'Length = 3;

   function Month_Name (Value : Month_Number) return String is
   begin
      case Value is
         when 1  => return "Jan";
         when 2  => return "Feb";
         when 3  => return "Mar";
         when 4  => return "Apr";
         when 5  => return "May";
         when 6  => return "Jun";
         when 7  => return "Jul";
         when 8  => return "Aug";
         when 9  => return "Sep";
         when 10 => return "Oct";
         when 11 => return "Nov";
         when 12 => return "Dec";
      end case;
   end Month_Name;

   function HTTP_Date
     (Weekday : Weekday_Number;
      Year    : Year_Number;
      Month   : Month_Number;
      Day     : Day_Number;
      Hour    : Hour_Number;
      Minute  : Minute_Number;
      Second  : Second_Number) return String
   is
      Result : String (1 .. 29) := "Mon, 01 Jan 1900 00:00:00 GMT";
   begin
      Result (1 .. 3) := Weekday_Name (Weekday);
      Result (6) := Digit (Day / 10);
      Result (7) := Digit (Day mod 10);
      Result (9 .. 11) := Month_Name (Month);
      Result (13) := Digit ((Year / 1_000) mod 10);
      Result (14) := Digit ((Year / 100) mod 10);
      Result (15) := Digit ((Year / 10) mod 10);
      Result (16) := Digit (Year mod 10);
      Result (18) := Digit (Hour / 10);
      Result (19) := Digit (Hour mod 10);
      Result (21) := Digit (Minute / 10);
      Result (22) := Digit (Minute mod 10);
      Result (24) := Digit (Second / 10);
      Result (25) := Digit (Second mod 10);
      return Result;
   end HTTP_Date;

   function Parse_Month (Name : String) return Natural
   with
     Pre  => Name'Length = 3,
     Post => Parse_Month'Result = 0 or else Parse_Month'Result in Month_Number;

   function Parse_Month (Name : String) return Natural is
   begin
      if Name = "Jan" then return 1;
      elsif Name = "Feb" then return 2;
      elsif Name = "Mar" then return 3;
      elsif Name = "Apr" then return 4;
      elsif Name = "May" then return 5;
      elsif Name = "Jun" then return 6;
      elsif Name = "Jul" then return 7;
      elsif Name = "Aug" then return 8;
      elsif Name = "Sep" then return 9;
      elsif Name = "Oct" then return 10;
      elsif Name = "Nov" then return 11;
      elsif Name = "Dec" then return 12;
      else return 0;
      end if;
   end Parse_Month;

   function Digit_Value (Ch : Character) return Natural
   with
     Pre  => Ch in '0' .. '9',
     Post => Digit_Value'Result in 0 .. 9;

   function Digit_Value (Ch : Character) return Natural is
   begin
      return Character'Pos (Ch) - Character'Pos ('0');
   end Digit_Value;

   procedure Parse_HTTP_Date
     (Value   : String;
      Year    : out Natural;
      Month   : out Natural;
      Day     : out Natural;
      Hour    : out Natural;
      Minute  : out Natural;
      Second  : out Natural;
      Success : out Boolean)
   is
      F : constant Integer := Value'First - 1;
      Raw_Year, Raw_Month, Raw_Day, Raw_Hour, Raw_Minute, Raw_Second : Natural;
   begin
      Year := 0; Month := 0; Day := 0; Hour := 0; Minute := 0; Second := 0;
      Success := False;

      if Value'Length /= 29 then
         return;
      end if;

      if Value (F + 4) /= ',' or else Value (F + 5) /= ' '
        or else Value (F + 8) /= ' ' or else Value (F + 12) /= ' '
        or else Value (F + 17) /= ' ' or else Value (F + 20) /= ':'
        or else Value (F + 23) /= ':' or else Value (F + 26) /= ' '
        or else Value (F + 27 .. F + 29) /= "GMT"
      then
         return;
      end if;

      if not (Value (F + 1) in 'A' .. 'Z')
        or else not (Value (F + 2) in 'a' .. 'z')
        or else not (Value (F + 3) in 'a' .. 'z')
      then
         return;
      end if;

      if not (Value (F + 6) in '0' .. '9')
        or else not (Value (F + 7) in '0' .. '9')
        or else not (Value (F + 13) in '0' .. '9')
        or else not (Value (F + 14) in '0' .. '9')
        or else not (Value (F + 15) in '0' .. '9')
        or else not (Value (F + 16) in '0' .. '9')
        or else not (Value (F + 18) in '0' .. '9')
        or else not (Value (F + 19) in '0' .. '9')
        or else not (Value (F + 21) in '0' .. '9')
        or else not (Value (F + 22) in '0' .. '9')
        or else not (Value (F + 24) in '0' .. '9')
        or else not (Value (F + 25) in '0' .. '9')
      then
         return;
      end if;

      Raw_Month := Parse_Month (Value (F + 9 .. F + 11));
      if Raw_Month = 0 then
         return;
      end if;

      Raw_Day := 10 * Digit_Value (Value (F + 6)) + Digit_Value (Value (F + 7));
      Raw_Year :=
        1_000 * Digit_Value (Value (F + 13)) + 100 * Digit_Value (Value (F + 14))
        + 10 * Digit_Value (Value (F + 15)) + Digit_Value (Value (F + 16));
      Raw_Hour :=
        10 * Digit_Value (Value (F + 18)) + Digit_Value (Value (F + 19));
      Raw_Minute :=
        10 * Digit_Value (Value (F + 21)) + Digit_Value (Value (F + 22));
      Raw_Second :=
        10 * Digit_Value (Value (F + 24)) + Digit_Value (Value (F + 25));

      if Raw_Year not in Year_Number or else Raw_Day not in Day_Number
        or else Raw_Hour not in Hour_Number
        or else Raw_Minute not in Minute_Number
        or else Raw_Second not in Second_Number
      then
         return;
      end if;

      Year := Raw_Year;
      Month := Raw_Month;
      Day := Raw_Day;
      Hour := Raw_Hour;
      Minute := Raw_Minute;
      Second := Raw_Second;
      Success := True;
   end Parse_HTTP_Date;
end Stabbypossum_HTTP_Date_Format_Helpers;
