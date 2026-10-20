with Ada.Strings.Fixed;

package body Stabbypossum_HTTP_Structured_Signatures is
   use Ada.Strings.Unbounded;

   type Bare_Kind is
     (Bare_String, Bare_Integer, Bare_Token, Bare_Bytes, Bare_Boolean);

   type Bare_Value is record
      Kind       : Bare_Kind := Bare_String;
      Decoded    : Text;
      Serialized : Text;
      Integer_Value : Long_Long_Integer := 0;
      Boolean_Value : Boolean := False;
   end record;

   type Parameter_Item is record
      Name  : Text;
      Value : Bare_Value;
   end record;

   package Parameter_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => Parameter_Item);

   function Is_OWS (Ch : Character) return Boolean is
     (Ch = ' ' or else Ch = ASCII.HT);

   function Is_Key_First (Ch : Character) return Boolean is
     (Ch in 'a' .. 'z' or else Ch = '*');

   function Is_Key_Rest (Ch : Character) return Boolean is
     (Is_Key_First (Ch)
      or else Ch in '0' .. '9'
      or else Ch in '_' | '-' | '.');

   function Is_Token_First (Ch : Character) return Boolean is
     (Ch in 'A' .. 'Z' or else Ch in 'a' .. 'z' or else Ch = '*');

   function Is_Token_Rest (Ch : Character) return Boolean is
     (Is_Token_First (Ch)
      or else Ch in '0' .. '9'
      or else Ch in '!' | '#' | '$' | '%' | '&' | ''' | '*'
                  | '+' | '-' | '.' | '^' | '_' | '`' | '|' | '~'
                  | ':' | '/');

   function Is_Base64_Character (Ch : Character) return Boolean is
     (Ch in 'A' .. 'Z'
      or else Ch in 'a' .. 'z'
      or else Ch in '0' .. '9'
      or else Ch in '+' | '/' | '=');

   function Valid_Base64 (Value : String) return Boolean is
      Padding : Natural := 0;
   begin
      if Value'Length mod 4 /= 0 then
         return False;
      end if;
      for Index in Value'Range loop
         if Value (Index) = '=' then
            Padding := Padding + 1;
            if Padding > 2 or else Index < Value'Last - 1 then
               return False;
            end if;
         elsif Padding /= 0
           or else
             (Value (Index) not in 'A' .. 'Z'
              and then Value (Index) not in 'a' .. 'z'
              and then Value (Index) not in '0' .. '9'
              and then Value (Index) not in '+' | '/')
         then
            return False;
         end if;
      end loop;
      return True;
   end Valid_Base64;

   function Seen_Parameter
     (Items : Parameter_Vectors.Vector;
      Name  : String) return Boolean
   is
   begin
      for Item of Items loop
         if To_String (Item.Name) = Name then
            return True;
         end if;
      end loop;
      return False;
   end Seen_Parameter;

   function Seen_Input_Label
     (Items : Signature_Input_Vectors.Vector;
      Label : String) return Boolean
   is
   begin
      for Item of Items loop
         if To_String (Item.Label) = Label then
            return True;
         end if;
      end loop;
      return False;
   end Seen_Input_Label;

   function Seen_Value_Label
     (Items : Signature_Value_Vectors.Vector;
      Label : String) return Boolean
   is
   begin
      for Item of Items loop
         if To_String (Item.Label) = Label then
            return True;
         end if;
      end loop;
      return False;
   end Seen_Value_Label;

   procedure Skip_OWS (Header : String; Index : in out Natural) is
   begin
      while Index <= Header'Last and then Is_OWS (Header (Index)) loop
         Index := Index + 1;
      end loop;
   end Skip_OWS;

   procedure Parse_Key
     (Header : String;
      Index  : in out Natural;
      Key    : out Text;
      OK     : out Boolean)
   is
      First : constant Natural := Index;
   begin
      Key := Null_Unbounded_String;
      OK := Index <= Header'Last and then Is_Key_First (Header (Index));
      if not OK then
         return;
      end if;
      Index := Index + 1;
      while Index <= Header'Last and then Is_Key_Rest (Header (Index)) loop
         Index := Index + 1;
      end loop;
      Key := To_Unbounded_String (Header (First .. Index - 1));
   end Parse_Key;

   procedure Parse_String
     (Header     : String;
      Index      : in out Natural;
      Decoded    : out Text;
      Serialized : out Text;
      OK         : out Boolean)
   is
   begin
      Decoded := Null_Unbounded_String;
      Serialized := Null_Unbounded_String;
      OK := Index <= Header'Last and then Header (Index) = '"';
      if not OK then
         return;
      end if;
      Append (Serialized, '"');
      Index := Index + 1;
      while Index <= Header'Last loop
         if Header (Index) = '"' then
            Append (Serialized, '"');
            Index := Index + 1;
            return;
         elsif Header (Index) = '\' then
            if Index = Header'Last
              or else Header (Index + 1) not in '"' | '\'
            then
               OK := False;
               return;
            end if;
            Append (Decoded, Header (Index + 1));
            Append (Serialized, '\');
            Append (Serialized, Header (Index + 1));
            Index := Index + 2;
         elsif Character'Pos (Header (Index)) not in 16#20# .. 16#7E# then
            OK := False;
            return;
         else
            Append (Decoded, Header (Index));
            Append (Serialized, Header (Index));
            Index := Index + 1;
         end if;
         if Length (Decoded) > Max_Structured_Item_Length then
            OK := False;
            return;
         end if;
      end loop;
      OK := False;
   end Parse_String;

   procedure Parse_Bare
     (Header : String;
      Index  : in out Natural;
      Value  : out Bare_Value;
      OK     : out Boolean)
   is
      First : Natural;
   begin
      Value := (others => <>);
      OK := Index <= Header'Last;
      if not OK then
         return;
      elsif Header (Index) = '"' then
         Value.Kind := Bare_String;
         Parse_String
           (Header, Index, Value.Decoded, Value.Serialized, OK);
         return;
      elsif Header (Index) = ':' then
         Value.Kind := Bare_Bytes;
         First := Index + 1;
         Index := First;
         while Index <= Header'Last and then Header (Index) /= ':' loop
            if not Is_Base64_Character (Header (Index)) then
               OK := False;
               return;
            end if;
            Index := Index + 1;
         end loop;
         if Index > Header'Last
           or else Index - First > Max_Structured_Item_Length
         then
            OK := False;
            return;
         end if;
         if not Valid_Base64 (Header (First .. Index - 1)) then
            OK := False;
            return;
         end if;
         Value.Decoded := To_Unbounded_String
           (Header (First .. Index - 1));
         Value.Serialized := To_Unbounded_String
           (":" & Header (First .. Index - 1) & ":");
         Index := Index + 1;
         return;
      elsif Header (Index) = '?' then
         Value.Kind := Bare_Boolean;
         if Index = Header'Last
           or else Header (Index + 1) not in '0' | '1'
         then
            OK := False;
            return;
         end if;
         Value.Boolean_Value := Header (Index + 1) = '1';
         Value.Decoded := To_Unbounded_String
           ((if Value.Boolean_Value then "true" else "false"));
         Value.Serialized := To_Unbounded_String
           ((if Value.Boolean_Value then "?1" else "?0"));
         Index := Index + 2;
         return;
      elsif Header (Index) = '-'
        or else Header (Index) in '0' .. '9'
      then
         Value.Kind := Bare_Integer;
         First := Index;
         if Header (Index) = '-' then
            Index := Index + 1;
         end if;
         declare
            Digits_First : constant Natural := Index;
         begin
            while Index <= Header'Last
              and then Header (Index) in '0' .. '9'
            loop
               Index := Index + 1;
            end loop;
            if Index = Digits_First or else Index - Digits_First > 15
              or else (Index <= Header'Last and then Header (Index) = '.')
            then
               OK := False;
               return;
            end if;
         end;
         begin
            Value.Integer_Value :=
              Long_Long_Integer'Value (Header (First .. Index - 1));
         exception
            when others =>
               OK := False;
               return;
         end;
         Value.Decoded := To_Unbounded_String
           (Ada.Strings.Fixed.Trim
              (Long_Long_Integer'Image (Value.Integer_Value),
               Ada.Strings.Both));
         Value.Serialized := Value.Decoded;
         return;
      elsif Is_Token_First (Header (Index)) then
         Value.Kind := Bare_Token;
         First := Index;
         Index := Index + 1;
         while Index <= Header'Last
           and then Is_Token_Rest (Header (Index))
         loop
            Index := Index + 1;
         end loop;
         if Index - First > Max_Structured_Item_Length then
            OK := False;
            return;
         end if;
         Value.Decoded := To_Unbounded_String
           (Header (First .. Index - 1));
         Value.Serialized := Value.Decoded;
         return;
      end if;
      OK := False;
   end Parse_Bare;

   procedure Parse_Parameters
     (Header     : String;
      Index      : in out Natural;
      Items      : out Parameter_Vectors.Vector;
      Serialized : out Text;
      Status     : out Structured_Parse_Status)
   is
      OK : Boolean;
   begin
      Items.Clear;
      Serialized := Null_Unbounded_String;
      Status := Structured_Parse_OK;
      while Index <= Header'Last and then Header (Index) = ';' loop
         Index := Index + 1;
         declare
            Name : Text;
            Value : Bare_Value;
         begin
            Parse_Key (Header, Index, Name, OK);
            if not OK then
               Status := Structured_Parse_Malformed;
               return;
            elsif Seen_Parameter (Items, To_String (Name)) then
               Status := Structured_Parse_Duplicate;
               return;
            end if;

            if Index <= Header'Last and then Header (Index) = '=' then
               Index := Index + 1;
               Parse_Bare (Header, Index, Value, OK);
               if not OK then
                  Status := Structured_Parse_Malformed;
                  return;
               end if;
            else
               Value.Kind := Bare_Boolean;
               Value.Boolean_Value := True;
               Value.Decoded := To_Unbounded_String ("true");
               Value.Serialized := To_Unbounded_String ("?1");
            end if;

            Items.Append (Parameter_Item'(Name => Name, Value => Value));
            Append (Serialized, ";" & To_String (Name));
            if Value.Kind /= Bare_Boolean or else not Value.Boolean_Value then
               Append (Serialized, "=" & To_String (Value.Serialized));
            end if;
         end;
      end loop;
   end Parse_Parameters;

   procedure Apply_Component_Parameters
     (Items  : Parameter_Vectors.Vector;
      Result : in out Component_Descriptor;
      Status : out Structured_Parse_Status)
   is
   begin
      Status := Structured_Parse_OK;
      for Item of Items loop
         declare
            Name : constant String := To_String (Item.Name);
            Value : Bare_Value renames Item.Value;
         begin
            if Name in "req" | "tr" | "sf" | "bs" then
               if Value.Kind /= Bare_Boolean then
                  Status := Structured_Parse_Malformed;
                  return;
               elsif Name = "req" then
                  Result.Has_Req := True;
                  Result.Req := Value.Boolean_Value;
               elsif Name = "tr" then
                  Result.Has_Tr := True;
                  Result.Tr := Value.Boolean_Value;
               elsif Name = "sf" then
                  Result.Has_SF := True;
                  Result.SF := Value.Boolean_Value;
               else
                  Result.Has_BS := True;
                  Result.BS := Value.Boolean_Value;
               end if;
            elsif Name = "key" then
               if Value.Kind /= Bare_String then
                  Status := Structured_Parse_Malformed;
                  return;
               end if;
               Result.Has_Key := True;
               Result.Key := Value.Decoded;
            elsif Name = "name" then
               if Value.Kind /= Bare_String then
                  Status := Structured_Parse_Malformed;
                  return;
               end if;
               Result.Has_Name := True;
               Result.Query_Name := Value.Decoded;
            else
               Status := Structured_Parse_Malformed;
               return;
            end if;
         end;
      end loop;
   end Apply_Component_Parameters;

   function Same_Component
     (Left, Right : Component_Descriptor) return Boolean
   is
   begin
      return Left.Name = Right.Name
        and then Left.Has_Req = Right.Has_Req and then Left.Req = Right.Req
        and then Left.Has_Tr = Right.Has_Tr and then Left.Tr = Right.Tr
        and then Left.Has_SF = Right.Has_SF and then Left.SF = Right.SF
        and then Left.Has_BS = Right.Has_BS and then Left.BS = Right.BS
        and then Left.Has_Key = Right.Has_Key and then Left.Key = Right.Key
        and then Left.Has_Name = Right.Has_Name
        and then Left.Query_Name = Right.Query_Name;
   end Same_Component;

   procedure Apply_Signature_Parameters
     (Items  : Parameter_Vectors.Vector;
      Result : in out Signature_Input_Member;
      Status : out Structured_Parse_Status)
   is
   begin
      Status := Structured_Parse_OK;
      for Item of Items loop
         declare
            Name : constant String := To_String (Item.Name);
            Value : Bare_Value renames Item.Value;
         begin
            if Name = "created" or else Name = "expires" then
               if Value.Kind /= Bare_Integer then
                  Status := Structured_Parse_Malformed;
                  return;
               elsif Name = "created" then
                  Result.Has_Created := True;
                  Result.Created := Value.Integer_Value;
               else
                  Result.Has_Expires := True;
                  Result.Expires := Value.Integer_Value;
               end if;
            elsif Name in "keyid" | "alg" | "nonce" | "tag" then
               if Value.Kind /= Bare_String then
                  Status := Structured_Parse_Malformed;
                  return;
               elsif Name = "keyid" then
                  Result.Key_ID := Value.Decoded;
               elsif Name = "alg" then
                  Result.Algorithm := Value.Decoded;
               elsif Name = "nonce" then
                  Result.Nonce := Value.Decoded;
               else
                  Result.Tag := Value.Decoded;
               end if;
            end if;
            -- Unknown registered extension parameters remain covered by the
            -- canonical Parameters value, but do not affect this profile.
         end;
      end loop;
   end Apply_Signature_Parameters;

   procedure Parse_Signature_Input
     (Header  : String;
      Members : out Signature_Input_Vectors.Vector;
      Status  : out Structured_Parse_Status)
   is
      Index : Natural := Header'First;
      OK : Boolean;
   begin
      Members.Clear;
      if Header'Length = 0 then
         Status := Structured_Parse_Empty;
         return;
      elsif Header'Length > Max_Structured_Field_Length then
         Status := Structured_Parse_Too_Large;
         return;
      end if;

      loop
         Skip_OWS (Header, Index);
         declare
            Result : Signature_Input_Member;
            Label : Text;
            Params, Component_Params : Parameter_Vectors.Vector;
            Params_Serialized, Component_Params_Serialized : Text;
         begin
            Parse_Key (Header, Index, Label, OK);
            if not OK then
               Status := Structured_Parse_Malformed;
               return;
            elsif Seen_Input_Label (Members, To_String (Label)) then
               Status := Structured_Parse_Duplicate;
               return;
            end if;
            Result.Label := Label;
            Skip_OWS (Header, Index);
            if Index > Header'Last or else Header (Index) /= '=' then
               Status := Structured_Parse_Malformed;
               return;
            end if;
            Index := Index + 1;
            Skip_OWS (Header, Index);
            if Index > Header'Last or else Header (Index) /= '(' then
               Status := Structured_Parse_Malformed;
               return;
            end if;
            Index := Index + 1;
            Append (Result.Parameters, '(');
            Skip_OWS (Header, Index);

            while Index <= Header'Last and then Header (Index) /= ')' loop
               if Natural (Result.Components.Length) >=
                 Max_Covered_Components
               then
                  Status := Structured_Parse_Too_Large;
                  return;
               end if;
               declare
                  Component : Component_Descriptor;
                  Name_Serialized : Text;
               begin
                  Parse_String
                    (Header, Index, Component.Name, Name_Serialized, OK);
                  if not OK then
                     Status := Structured_Parse_Malformed;
                     return;
                  end if;
                  Parse_Parameters
                    (Header, Index, Component_Params,
                     Component_Params_Serialized, Status);
                  if Status /= Structured_Parse_OK then
                     return;
                  end if;
                  Component.Serialized := Name_Serialized
                    & Component_Params_Serialized;
                  Apply_Component_Parameters
                    (Component_Params, Component, Status);
                  if Status /= Structured_Parse_OK then
                     return;
                  end if;
                  for Existing of Result.Components loop
                     if Same_Component (Existing, Component) then
                        Status := Structured_Parse_Duplicate;
                        return;
                     end if;
                  end loop;
                  if not Result.Components.Is_Empty then
                     Append (Result.Parameters, ' ');
                  end if;
                  Append (Result.Parameters, To_String (Component.Serialized));
                  Result.Components.Append (Component);
               end;
               if Index <= Header'Last and then Header (Index) /= ')' then
                  if Header (Index) /= ' ' then
                     Status := Structured_Parse_Malformed;
                     return;
                  end if;
                  while Index <= Header'Last and then Header (Index) = ' ' loop
                     Index := Index + 1;
                  end loop;
               end if;
            end loop;
            if Index > Header'Last or else Header (Index) /= ')' then
               Status := Structured_Parse_Malformed;
               return;
            end if;
            Index := Index + 1;
            Append (Result.Parameters, ')');
            Parse_Parameters
              (Header, Index, Params, Params_Serialized, Status);
            if Status /= Structured_Parse_OK then
               return;
            end if;
            Append (Result.Parameters, To_String (Params_Serialized));
            Apply_Signature_Parameters (Params, Result, Status);
            if Status /= Structured_Parse_OK then
               return;
            end if;
            Members.Append (Result);
            if Natural (Members.Length) > Max_Signature_Members then
               Status := Structured_Parse_Too_Large;
               return;
            end if;
         end;

         Skip_OWS (Header, Index);
         exit when Index > Header'Last;
         if Header (Index) /= ',' then
            Status := Structured_Parse_Malformed;
            return;
         end if;
         Index := Index + 1;
         Skip_OWS (Header, Index);
         if Index > Header'Last then
            Status := Structured_Parse_Malformed;
            return;
         end if;
      end loop;
      Status := Structured_Parse_OK;
   exception
      when others =>
         Members.Clear;
         Status := Structured_Parse_Malformed;
   end Parse_Signature_Input;

   procedure Parse_Signature
     (Header  : String;
      Members : out Signature_Value_Vectors.Vector;
      Status  : out Structured_Parse_Status)
   is
      Index : Natural := Header'First;
      OK : Boolean;
   begin
      Members.Clear;
      if Header'Length = 0 then
         Status := Structured_Parse_Empty;
         return;
      elsif Header'Length > Max_Structured_Field_Length then
         Status := Structured_Parse_Too_Large;
         return;
      end if;

      loop
         Skip_OWS (Header, Index);
         declare
            Label : Text;
            Value : Bare_Value;
         begin
            Parse_Key (Header, Index, Label, OK);
            if not OK then
               Status := Structured_Parse_Malformed;
               return;
            elsif Seen_Value_Label (Members, To_String (Label)) then
               Status := Structured_Parse_Duplicate;
               return;
            end if;
            Skip_OWS (Header, Index);
            if Index > Header'Last or else Header (Index) /= '=' then
               Status := Structured_Parse_Malformed;
               return;
            end if;
            Index := Index + 1;
            Skip_OWS (Header, Index);
            Parse_Bare (Header, Index, Value, OK);
            if not OK or else Value.Kind /= Bare_Bytes then
               Status := Structured_Parse_Malformed;
               return;
            end if;
            Members.Append
              (Signature_Value_Member'
                 (Label => Label, Signature => Value.Decoded));
            if Natural (Members.Length) > Max_Signature_Members then
               Status := Structured_Parse_Too_Large;
               return;
            end if;
         end;
         Skip_OWS (Header, Index);
         exit when Index > Header'Last;
         if Header (Index) /= ',' then
            Status := Structured_Parse_Malformed;
            return;
         end if;
         Index := Index + 1;
         Skip_OWS (Header, Index);
         if Index > Header'Last then
            Status := Structured_Parse_Malformed;
            return;
         end if;
      end loop;
      Status := Structured_Parse_OK;
   exception
      when others =>
         Members.Clear;
         Status := Structured_Parse_Malformed;
   end Parse_Signature;

   function Signature_For
     (Members : Signature_Value_Vectors.Vector;
      Label   : String) return String
   is
   begin
      for Item of Members loop
         if To_String (Item.Label) = Label then
            return To_String (Item.Signature);
         end if;
      end loop;
      return "";
   end Signature_For;
end Stabbypossum_HTTP_Structured_Signatures;
