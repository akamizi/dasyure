with Ada.Strings.Fixed;
with Stabbypossum_Form_Boundary;
package body Stabbypossum_HTTP_Parameters is
   use Ada.Strings.Unbounded;
   procedure Add (Items : in out List; Name, Value : String) is
   begin
      Items.Values.Append (Pair'(To_Unbounded_String (Name), To_Unbounded_String (Value)));
   end Add;
   procedure Parse (Items : in out List; Form : String) is
      Cursor : Natural := Form'First;
   begin
      while Cursor <= Form'Last loop
         declare
            Amp : constant Natural := Ada.Strings.Fixed.Index (Form (Cursor .. Form'Last), "&");
            Last : constant Natural := (if Amp = 0 then Form'Last else Amp - 1);
            Part : constant String := Form (Cursor .. Last);
            Eq : constant Natural := Ada.Strings.Fixed.Index (Part, "=");
         begin
            if Part /= "" then
               Add (Items,
                 Stabbypossum_Form_Boundary.URL_Decode
                   (if Eq = 0 then Part else Part (Part'First .. Eq - 1)),
                 (if Eq = 0 then "" else Stabbypossum_Form_Boundary.URL_Decode (Part (Eq + 1 .. Part'Last))));
            end if;
            exit when Amp = 0;
            Cursor := Amp + 1;
         end;
      end loop;
   end Parse;
   function Get (Items : List; Name : String; N : Positive := 1) return String is
      Seen : Natural := 0;
   begin
      for Item of Items.Values loop
         if To_String (Item.Name) = Name then
            Seen := Seen + 1;
            if Seen = N then return To_String (Item.Value); end if;
         end if;
      end loop;
      return "";
   end Get;
   function Exist (Items : List; Name : String) return Boolean is
   begin
      for Item of Items.Values loop
         if To_String (Item.Name) = Name then return True; end if;
      end loop;
      return False;
   end Exist;
end Stabbypossum_HTTP_Parameters;
