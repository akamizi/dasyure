with Ada.Calendar.Formatting;
with Ada.Strings.Fixed;

with GNAT.MD5;

with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Spool_Helpers;

package body Stabbypossum_Maildir_Names is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;

   Separator : constant Character := '_';
   Suffix    : constant String := ".json";
   Max_Kind  : constant := 64;

   function MD5 (Identity : String) return String is
     (GNAT.MD5.Digest (Identity));

   function Is_Digit (C : Character) return Boolean is (C in '0' .. '9');

   function Posted_Field (Created_At : String) return String is
      --  YYYY-MM-DDTHH:MM:SS, the rest (fraction, zone) ignored: our
      --  projections write UTC.
      F : constant Natural := Created_At'First;
   begin
      if Created_At'Length < 19
        or else Created_At (F + 4) /= '-' or else Created_At (F + 7) /= '-'
        or else Created_At (F + 10) not in 'T' | ' '
        or else Created_At (F + 13) /= ':' or else Created_At (F + 16) /= ':'
      then
         return "0";
      end if;
      declare
         Field : constant String :=
           Created_At (F .. F + 3) & Created_At (F + 5 .. F + 6)
           & Created_At (F + 8 .. F + 9) & "T"
           & Created_At (F + 11 .. F + 12) & Created_At (F + 14 .. F + 15)
           & Created_At (F + 17 .. F + 18) & "Z";
      begin
         for Index in Field'Range loop
            if Index /= Field'First + 8 and then Index /= Field'Last
              and then not Is_Digit (Field (Index))
            then
               return "0";
            end if;
         end loop;
         return Field;
      end;
   end Posted_Field;

   function Kind_Field
     (Is_Notification   : Boolean;
      Notification_Type : String) return String
   is
      Kind : String := Notification_Type;
   begin
      if not Is_Notification then
         return "status";
      end if;
      for C of Kind loop
         if C = '_' then
            C := '-';
         elsif C not in 'a' .. 'z' | '0' .. '9' | '-' then
            C := 'x';
         end if;
      end loop;
      return "notification-"
        & (if Kind = "" then "x"
           elsif Kind'Length > Max_Kind - 13
           then Kind (Kind'First .. Kind'First + Max_Kind - 14)
           else Kind);
   end Kind_Field;

   function Valid_Posted (Value : String) return Boolean is
   begin
      if Value = "0" then
         return True;
      elsif Value'Length /= 16
        or else Value (Value'First + 8) /= 'T'
        or else Value (Value'Last) /= 'Z'
      then
         return False;
      end if;
      for Index in Value'Range loop
         if Index /= Value'First + 8 and then Index /= Value'Last
           and then not Is_Digit (Value (Index))
         then
            return False;
         end if;
      end loop;
      return True;
   end Valid_Posted;

   function Valid_MD5 (Value : String) return Boolean is
     (Value'Length = 32
      and then (for all C of Value => C in '0' .. '9' | 'a' .. 'f'));

   function Valid_Kind (Value : String) return Boolean is
     (Value'Length in 1 .. Max_Kind
      and then (for all C of Value => C in 'a' .. 'z' | '0' .. '9' | '-'));

   function Make
     (Arrival, Posted, Entry_MD5, Object_MD5, Kind, Version : String;
      Search : Character := No_Search)
      return Copy_Name is
   begin
      return
        (Arrival    => To_Unbounded_String (Arrival),
         Posted     => To_Unbounded_String (Posted),
         Entry_MD5  => To_Unbounded_String (Entry_MD5),
         Object_MD5 => To_Unbounded_String (Object_MD5),
         Kind       => To_Unbounded_String (Kind),
         Version    => To_Unbounded_String (Version),
         Search     => Search,
         Valid      =>
           Search in No_Search | Searchable | Unsearchable
           and then
           Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key (Arrival)
           and then Valid_Posted (Posted)
           and then Valid_MD5 (Entry_MD5)
           and then Valid_MD5 (Object_MD5)
           and then Valid_Kind (Kind)
           and then Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
             (Version));
   end Make;

   function Image (Name : Copy_Name) return String is
     (To_String (Name.Arrival) & Separator & To_String (Name.Posted)
      & Separator & To_String (Name.Entry_MD5)
      & Separator & To_String (Name.Object_MD5)
      & Separator & To_String (Name.Kind)
      & Separator & To_String (Name.Version)
      & (if Name.Search = No_Search then "" else Separator & Name.Search)
      & Suffix);

   function Parse (File_Name : String) return Copy_Name is
      Invalid : constant Copy_Name := (others => <>);
      Fields  : array (1 .. 7) of Natural := [others => 0];
      Count   : Natural := 1;
   begin
      if File_Name'Length <= Suffix'Length
        or else Ada.Strings.Fixed.Tail (File_Name, Suffix'Length) /= Suffix
      then
         return Invalid;
      end if;
      declare
         Stem : constant String :=
           File_Name (File_Name'First .. File_Name'Last - Suffix'Length);
      begin
         Fields (1) := Stem'First;
         for Index in Stem'Range loop
            if Stem (Index) = Separator then
               if Count = Fields'Last then
                  return Invalid;
               end if;
               Count := Count + 1;
               Fields (Count) := Index + 1;
            end if;
         end loop;
         if Count < 6 then
            return Invalid;
         end if;
         declare
            function Part (N : Positive) return String is
              (Stem (Fields (N)
                     .. (if N = Count then Stem'Last
                         else Fields (N + 1) - 2)));
         begin
            if Count = 7 then
               --  The search field is one letter, or the name is not ours.
               if Part (7)'Length /= 1 then
                  return Invalid;
               end if;
               return Make (Part (1), Part (2), Part (3), Part (4), Part (5),
                            Part (6), Part (7) (Part (7)'First));
            end if;
            return Make (Part (1), Part (2), Part (3), Part (4), Part (5),
                         Part (6));
         end;
      end;
   exception
      when others =>
         return Invalid;
   end Parse;

   function Reference_Time
     (Name  : Copy_Name;
      Known : out Boolean) return Ada.Calendar.Time
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      Metadata : constant Stabbypossum_Spool_Helpers.V2_Queue_ID_Metadata :=
        Stabbypossum_Spool_Helpers.Parse_V2_Queue_ID (To_String (Name.Arrival));
      Entered, Posted : Ada.Calendar.Time := Epoch;
      Has_Entered, Has_Posted : Boolean := False;
      P : constant String := To_String (Name.Posted);
   begin
      if Metadata.Valid then
         Entered := Epoch
           + Duration (Metadata.Timestamp_Us / 1_000_000)
           + Duration (Metadata.Timestamp_Us mod 1_000_000) / 1_000_000.0;
         Has_Entered := True;
      end if;
      --  A post without a date is projected as 1970-01-01T00:00:00Z (a
      --  boost's Announce without published): no date, the arrival counts.
      if P /= "0" and then P /= "19700101T000000Z" and then P'Length = 16
      then
         begin
            Posted := Ada.Calendar.Formatting.Time_Of
              (Year   => Ada.Calendar.Year_Number'Value (P (P'First .. P'First + 3)),
               Month  => Ada.Calendar.Month_Number'Value (P (P'First + 4 .. P'First + 5)),
               Day    => Ada.Calendar.Day_Number'Value (P (P'First + 6 .. P'First + 7)),
               Hour   => Ada.Calendar.Formatting.Hour_Number'Value
                 (P (P'First + 9 .. P'First + 10)),
               Minute => Ada.Calendar.Formatting.Minute_Number'Value
                 (P (P'First + 11 .. P'First + 12)),
               Second => Ada.Calendar.Formatting.Second_Number'Value
                 (P (P'First + 13 .. P'First + 14)),
               Time_Zone => 0);
            Has_Posted := True;
         exception
            when others =>
               Has_Posted := False;
         end;
      end if;
      Known := Has_Entered or else Has_Posted;
      if Has_Entered and then Has_Posted then
         return (if Posted < Entered then Posted else Entered);
      elsif Has_Posted then
         return Posted;
      else
         return Entered;
      end if;
   end Reference_Time;

end Stabbypossum_Maildir_Names;
