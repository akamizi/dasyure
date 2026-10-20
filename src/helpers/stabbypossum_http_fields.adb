with Ada.Characters.Handling;
with Stabbypossum_HTTP_Field_Helpers;
package body Stabbypossum_HTTP_Fields is
   use Ada.Strings.Unbounded;
   package Policy renames Stabbypossum_HTTP_Field_Helpers;
   function Matches (Left : Unbounded_String; Right : String) return Boolean is
     (Ada.Characters.Handling.To_Lower (To_String (Left)) =
        Ada.Characters.Handling.To_Lower (Right));
   procedure Try_Add
     (Headers : in out List; Name, Value : String; Result : out Add_Result;
      Max_Bytes : Natural := Default_Max_Bytes;
      Max_Fields : Natural := Default_Max_Fields)
   is
   begin
      Result := Invalid_Header;
      if not Policy.Name_Valid (Name) or else not Policy.Value_Valid (Value) then
         return;
      end if;
      Result := Limit_Exceeded;
      if Count (Headers) >= Max_Fields
        or else not Policy.Fits (Headers.Bytes, Name'Length, Value'Length, Max_Bytes)
      then
         return;
      end if;
      Headers.Items.Append
        (Field'(Name => To_Unbounded_String (Name), Value => To_Unbounded_String (Value)));
      Headers.Bytes := Headers.Bytes + Name'Length + Value'Length;
      Result := Added;
   exception
      when Storage_Error => Result := Allocation_Failed;
   end Try_Add;
   procedure Add (Headers : in out List; Name, Value : String) is
      Result : Add_Result;
   begin
      Try_Add (Headers, Name, Value, Result);
      if Result /= Added then
         raise Constraint_Error with "HTTP header rejected: " & Add_Result'Image (Result);
      end if;
   end Add;

   procedure Parse_Response
     (Wire : String; Headers : out List; Result : out Add_Result)
   is
      Parsed : List;
      First : Integer := Wire'First;
      Last, Colon : Integer;
      Seen_Status : Boolean := False;
   begin
      Headers := Empty_List;
      Result := Invalid_Header;
      if Wire'Length > Default_Max_Bytes then
         Result := Limit_Exceeded;
         return;
      end if;
      while First <= Wire'Last loop
         Last := First;
         while Last <= Wire'Last and then Wire (Last) /= ASCII.LF loop
            Last := Last + 1;
         end loop;
         if Last > Wire'Last or else Last = First
           or else Wire (Last - 1) /= ASCII.CR
         then return; end if;
         declare
            Line : constant String := Wire (First .. Last - 2);
         begin
            if Line'Length >= 5 and then Line (Line'First .. Line'First + 4) = "HTTP/" then
               Clear (Parsed);
               Seen_Status := True;
            elsif Line'Length /= 0 then
               if not Seen_Status then return; end if;
               Colon := Line'First;
               while Colon <= Line'Last and then Line (Colon) /= ':' loop
                  Colon := Colon + 1;
               end loop;
               if Colon > Line'Last then return; end if;
               declare
                  Value_First : Integer := Colon + 1;
                  Value_Last : Integer := Line'Last;
                  Added_Field : Add_Result;
               begin
                  while Value_First <= Value_Last and then
                    Line (Value_First) in ' ' | ASCII.HT
                  loop Value_First := Value_First + 1; end loop;
                  while Value_Last >= Value_First and then
                    Line (Value_Last) in ' ' | ASCII.HT
                  loop Value_Last := Value_Last - 1; end loop;
                  Try_Add (Parsed, Line (Line'First .. Colon - 1),
                           Line (Value_First .. Value_Last), Added_Field);
                  if Added_Field /= Added then
                     Result := Added_Field;
                     return;
                  end if;
               end;
            end if;
         end;
         First := Last + 1;
      end loop;
      if not Seen_Status then return; end if;
      Headers := Parsed;
      Result := Added;
   exception
      when others =>
         Clear (Headers);
         Result := Allocation_Failed;
   end Parse_Response;

   procedure Clear (Headers : in out List) is
   begin
      Headers.Items.Clear;
      Headers.Bytes := 0;
   end Clear;
   procedure Try_Update
     (Headers : in out List; Name, Value : String; Result : out Add_Result;
      N : Positive := 1; Max_Bytes : Natural := Default_Max_Bytes)
   is
      Seen : Natural := 0;
   begin
      Result := Invalid_Header;
      if not Policy.Name_Valid (Name) or else not Policy.Value_Valid (Value) then
         return;
      end if;
      for Index in 1 .. Count (Headers) loop
         if Matches (Headers.Items (Index).Name, Name) then
            Seen := Seen + 1;
            if Seen = N then
               declare
                  Old : constant Field := Headers.Items (Index);
                  Remaining : constant Natural :=
                    Headers.Bytes - Length (Old.Name) - Length (Old.Value);
               begin
                  Result := Limit_Exceeded;
                  if not Policy.Fits (Remaining, Name'Length, Value'Length, Max_Bytes) then
                     return;
                  end if;
                  Headers.Items.Replace_Element
                    (Index, Field'(To_Unbounded_String (Name), To_Unbounded_String (Value)));
                  Headers.Bytes := Remaining + Name'Length + Value'Length;
                  Result := Added;
                  return;
               end;
            end if;
         end if;
      end loop;
      Try_Add (Headers, Name, Value, Result, Max_Bytes => Max_Bytes);
   exception
      when Storage_Error => Result := Allocation_Failed;
   end Try_Update;
   function Count (Headers : List) return Natural is (Natural (Headers.Items.Length));
   function Byte_Count (Headers : List) return Natural is (Headers.Bytes);
   function Wire_Bytes (Headers : List) return Natural is
     (Policy.Wire_Size (Headers.Bytes, Count (Headers)));
   function Get_Name (Headers : List; Index : Positive) return String is
     (if Index <= Count (Headers) then To_String (Headers.Items (Index).Name) else "");
   function Get_Value (Headers : List; Index : Positive) return String is
     (if Index <= Count (Headers) then To_String (Headers.Items (Index).Value) else "");
   function Get_Values (Headers : List; Name : String) return String is
      Joined : Unbounded_String;
      Found : Boolean := False;
   begin
      for Item of Headers.Items loop
         if Matches (Item.Name, Name) then
            if Found then
               Append (Joined, ", ");
            end if;
            Append (Joined, Item.Value);
            Found := True;
         end if;
      end loop;
      return To_String (Joined);
   end Get_Values;
   function Occurrences (Headers : List; Name : String) return Natural is
      Found : Natural := 0;
   begin
      for Item of Headers.Items loop
         if Matches (Item.Name, Name) then
            Found := Found + 1;
         end if;
      end loop;
      return Found;
   end Occurrences;
end Stabbypossum_HTTP_Fields;
