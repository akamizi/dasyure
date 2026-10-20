with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with Stabbypossum_String_Helpers;

package body Stabbypossum_Form_Boundary is
   use Ada.Strings.Unbounded;

   function URL_Decode (Value : String; Plus_As_Space : Boolean := True) return String is
      Result : Unbounded_String;
      Index  : Natural := Value'First;
   begin
      while Index <= Value'Last loop
         if Plus_As_Space and then Value (Index) = '+' then
            Append (Result, ' ');
            Index := Index + 1;
         elsif Value (Index) = '%'
           and then Index + 2 <= Value'Last
           and then Stabbypossum_String_Helpers.Hex_Value (Value (Index + 1)) >= 0
           and then Stabbypossum_String_Helpers.Hex_Value (Value (Index + 2)) >= 0
         then
            Append
              (Result,
               Character'Val
                 (Stabbypossum_String_Helpers.Hex_Value (Value (Index + 1)) * 16
                  + Stabbypossum_String_Helpers.Hex_Value (Value (Index + 2))));
            Index := Index + 3;
         else
            Append (Result, Value (Index));
            Index := Index + 1;
         end if;
      end loop;

      return To_String (Result);
   end URL_Decode;

   function Parameter (Form, Name : String) return String is
      Cursor : Natural := Form'First;
   begin
      while Cursor <= Form'Last loop
         declare
            Amp  : constant Natural :=
              Ada.Strings.Fixed.Index (Form (Cursor .. Form'Last), "&");
            Last : constant Natural :=
              (if Amp = 0 then Form'Last else Amp - 1);
            Pair : constant String := Form (Cursor .. Last);
            Eq   : constant Natural := Ada.Strings.Fixed.Index (Pair, "=");
         begin
            if Eq /= 0
              and then URL_Decode (Pair (Pair'First .. Eq - 1)) = Name
            then
               return URL_Decode (Pair (Eq + 1 .. Pair'Last));
            end if;

            exit when Amp = 0;
            Cursor := Amp + 1;
         end;
      end loop;

      return "";
   exception
      when others =>
         return "";
   end Parameter;

   function Parameter_Exists (Form, Name : String) return Boolean is
      Cursor : Natural := Form'First;
   begin
      while Cursor <= Form'Last loop
         declare
            Amp  : constant Natural :=
              Ada.Strings.Fixed.Index (Form (Cursor .. Form'Last), "&");
            Last : constant Natural :=
              (if Amp = 0 then Form'Last else Amp - 1);
            Pair : constant String := Form (Cursor .. Last);
            Eq   : constant Natural := Ada.Strings.Fixed.Index (Pair, "=");
         begin
            if Eq /= 0
              and then URL_Decode (Pair (Pair'First .. Eq - 1)) = Name
            then
               return True;
            end if;

            exit when Amp = 0;
            Cursor := Amp + 1;
         end;
      end loop;

      return False;
   exception
      when others =>
         return False;
   end Parameter_Exists;

   function Parameter_Count (Form, Name : String) return Natural is
      Cursor : Natural := Form'First;
      Count  : Natural := 0;
   begin
      while Cursor <= Form'Last loop
         declare
            Amp  : constant Natural :=
              Ada.Strings.Fixed.Index (Form (Cursor .. Form'Last), "&");
            Last : constant Natural :=
              (if Amp = 0 then Form'Last else Amp - 1);
            Pair : constant String := Form (Cursor .. Last);
            Eq   : constant Natural := Ada.Strings.Fixed.Index (Pair, "=");
         begin
            if Eq /= 0
              and then URL_Decode (Pair (Pair'First .. Eq - 1)) = Name
            then
               Count := Count + 1;
            end if;

            exit when Amp = 0;
            Cursor := Amp + 1;
         end;
      end loop;

      return Count;
   exception
      when others =>
         return 0;
   end Parameter_Count;

   function Parameters
     (Form      : String;
      Name      : String;
      Separator : Character) return String
   is
      Cursor : Natural := Form'First;
      Result : Unbounded_String;
   begin
      while Cursor <= Form'Last loop
         declare
            Amp  : constant Natural :=
              Ada.Strings.Fixed.Index (Form (Cursor .. Form'Last), "&");
            Last : constant Natural :=
              (if Amp = 0 then Form'Last else Amp - 1);
            Pair : constant String := Form (Cursor .. Last);
            Eq   : constant Natural := Ada.Strings.Fixed.Index (Pair, "=");
         begin
            if Eq /= 0
              and then URL_Decode (Pair (Pair'First .. Eq - 1)) = Name
            then
               if Length (Result) > 0 then
                  Append (Result, Separator);
               end if;

               Append (Result, URL_Decode (Pair (Eq + 1 .. Pair'Last)));
            end if;

            exit when Amp = 0;
            Cursor := Amp + 1;
         end;
      end loop;

      return To_String (Result);
   exception
      when others =>
         return "";
   end Parameters;
end Stabbypossum_Form_Boundary;
