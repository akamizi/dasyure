with Ada.Containers;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;

with Stabbypossum_JSON_Lexical_Helpers;
with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Sanitization_Helpers;

package body Stabbypossum_JSON_Lexical_Boundary is
   use Ada.Strings.Unbounded;
   use type Stabbypossum_JSON_Lexical_Helpers.String_Context;

   package Name_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (Element_Type        => String,
      Hash                => Ada.Strings.Hash,
      Equivalent_Elements => "=");

   type Object_Context is (Root_Object, Acquired_Raw_Object, Other_Object);

   function Scan_Object
     (Input   : String;
      Profile : Scan_Profile) return Scan_Report
   is
      Report : Scan_Report :=
        (Status        => Invalid_JSON,
         Input_Bytes   => Input'Length,
         Node_Count    => 0,
         Maximum_Depth => 0);
      Hard_Limit : constant Positive :=
        (case Profile is
            when ActivityPub_Document =>
               Stabbypossum_Sanitization_Helpers.Max_ActivityPub_Raw_Body_Bytes,
            when Spool_Control =>
               Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes,
            when Timeline_Page =>
               Stabbypossum_Local_Delivery_Helpers.Max_Page_Bytes);
   begin
      if Input'Length = 0 then
         return Report;
      elsif Input'Length > Hard_Limit then
         Report.Status := Input_Too_Large;
         return Report;
      end if;

      declare
         Source : constant String (1 .. Input'Length) := Input;
         Position : Natural := Source'First;
         Depth : Natural := 0;
         Failure : Scan_Status := Scan_OK;

         procedure Fail (Status : Scan_Status) is
         begin
            if Failure = Scan_OK then
               Failure := Status;
               Report.Status := Status;
            end if;
         end Fail;

         function Failed return Boolean is
           (Failure /= Scan_OK);

         function Is_Whitespace (Value : Character) return Boolean is
           (Value = ' ' or else Value = ASCII.HT
            or else Value = ASCII.LF or else Value = ASCII.CR);

         procedure Skip_Whitespace is
         begin
            if Profile = ActivityPub_Document then
               while Position <= Source'Last
                 and then Is_Whitespace (Source (Position))
               loop
                  Position := Position + 1;
               end loop;
            end if;
         end Skip_Whitespace;

         function Hex_Value (Value : Character) return Integer is
         begin
            if Value in '0' .. '9' then
               return Character'Pos (Value) - Character'Pos ('0');
            elsif Value in 'a' .. 'f' then
               return Character'Pos (Value) - Character'Pos ('a') + 10;
            elsif Value in 'A' .. 'F' then
               return Character'Pos (Value) - Character'Pos ('A') + 10;
            end if;
            return -1;
         end Hex_Value;

         function Read_Hex_Quad (Value : out Natural) return Boolean is
            Digit : Integer;
            Work  : Natural := 0;
         begin
            if Position > Source'Last
              or else Source'Last - Position + 1 < 4
            then
               return False;
            end if;
            for Offset in 0 .. 3 loop
               Digit := Hex_Value (Source (Position + Offset));
               if Digit < 0 then
                  return False;
               end if;
               Work := Work * 16 + Natural (Digit);
            end loop;
            Position := Position + 4;
            Value := Work;
            return True;
         end Read_Hex_Quad;

         function Continuation (At_Position : Natural) return Boolean is
         begin
            return At_Position <= Source'Last
              and then Character'Pos (Source (At_Position)) in 16#80# .. 16#BF#;
         end Continuation;

         function Consume_UTF8 (Byte_Count : out Positive) return Boolean is
            First  : constant Natural := Character'Pos (Source (Position));
            Second : Natural := 0;
         begin
            if First <= 16#7F# then
               Byte_Count := 1;
               Position := Position + 1;
               return True;
            elsif First in 16#C2# .. 16#DF# then
               if not Continuation (Position + 1) then
                  return False;
               end if;
               Byte_Count := 2;
            elsif First in 16#E0# .. 16#EF# then
               if Source'Last - Position + 1 < 3
                 or else not Continuation (Position + 1)
                 or else not Continuation (Position + 2)
               then
                  return False;
               end if;
               Second := Character'Pos (Source (Position + 1));
               if (First = 16#E0# and then Second < 16#A0#)
                 or else (First = 16#ED# and then Second > 16#9F#)
               then
                  return False;
               end if;
               Byte_Count := 3;
            elsif First in 16#F0# .. 16#F4# then
               if Source'Last - Position + 1 < 4
                 or else not Continuation (Position + 1)
                 or else not Continuation (Position + 2)
                 or else not Continuation (Position + 3)
               then
                  return False;
               end if;
               Second := Character'Pos (Source (Position + 1));
               if (First = 16#F0# and then Second < 16#90#)
                 or else (First = 16#F4# and then Second > 16#8F#)
               then
                  return False;
               end if;
               Byte_Count := 4;
            else
               return False;
            end if;
            Position := Position + Byte_Count;
            return True;
         end Consume_UTF8;

         function Valid_UTF8_Input return Boolean is
            Cursor : Natural := Source'First;
            First  : Natural;
            Second : Natural;
            Width  : Positive;
         begin
            while Cursor <= Source'Last loop
               First := Character'Pos (Source (Cursor));
               if First <= 16#7F# then
                  Width := 1;
               elsif First in 16#C2# .. 16#DF# then
                  Width := 2;
                  if Source'Last - Cursor + 1 < Width
                    or else not Continuation (Cursor + 1)
                  then
                     return False;
                  end if;
               elsif First in 16#E0# .. 16#EF# then
                  Width := 3;
                  if Source'Last - Cursor + 1 < Width
                    or else not Continuation (Cursor + 1)
                    or else not Continuation (Cursor + 2)
                  then
                     return False;
                  end if;
                  Second := Character'Pos (Source (Cursor + 1));
                  if (First = 16#E0# and then Second < 16#A0#)
                    or else (First = 16#ED# and then Second > 16#9F#)
                  then
                     return False;
                  end if;
               elsif First in 16#F0# .. 16#F4# then
                  Width := 4;
                  if Source'Last - Cursor + 1 < Width
                    or else not Continuation (Cursor + 1)
                    or else not Continuation (Cursor + 2)
                    or else not Continuation (Cursor + 3)
                  then
                     return False;
                  end if;
                  Second := Character'Pos (Source (Cursor + 1));
                  if (First = 16#F0# and then Second < 16#90#)
                    or else (First = 16#F4# and then Second > 16#8F#)
                  then
                     return False;
                  end if;
               else
                  return False;
               end if;
               Cursor := Cursor + Width;
            end loop;
            return True;
         end Valid_UTF8_Input;

         procedure Append_Scalar
           (Value  : Natural;
            Target : in out Unbounded_String)
         is
         begin
            if Value <= 16#7F# then
               Append (Target, Character'Val (Value));
            elsif Value <= 16#7FF# then
               Append (Target, Character'Val (16#C0# + Value / 64));
               Append (Target, Character'Val (16#80# + Value mod 64));
            elsif Value <= 16#FFFF# then
               Append (Target, Character'Val (16#E0# + Value / 4_096));
               Append
                 (Target, Character'Val (16#80# + (Value / 64) mod 64));
               Append (Target, Character'Val (16#80# + Value mod 64));
            else
               Append (Target, Character'Val (16#F0# + Value / 262_144));
               Append
                 (Target, Character'Val (16#80# + (Value / 4_096) mod 64));
               Append
                 (Target, Character'Val (16#80# + (Value / 64) mod 64));
               Append (Target, Character'Val (16#80# + Value mod 64));
            end if;
         end Append_Scalar;

         procedure Parse_String
           (Context      : Stabbypossum_JSON_Lexical_Helpers.String_Context;
            Keep_Decoded : Boolean;
            Decoded      : out Unbounded_String)
         is
            Decoded_Bytes : Natural := 0;
            Unit          : Natural := 0;
            Low           : Natural := 0;
            UTF8_Bytes    : Positive := 1;

            procedure Account (Count : Positive) is
            begin
               if Decoded_Bytes > Natural'Last - Count then
                  Fail (String_Limit_Exceeded);
                  return;
               end if;
               Decoded_Bytes := Decoded_Bytes + Count;
               if not Stabbypossum_JSON_Lexical_Helpers.String_Length_Allowed
                 (Context, Decoded_Bytes)
               then
                  Fail
                    (if Context =
                       Stabbypossum_JSON_Lexical_Helpers.Member_Name_String
                     then Member_Name_Limit_Exceeded
                     else String_Limit_Exceeded);
               end if;
            end Account;
         begin
            Decoded := Null_Unbounded_String;
            if Position > Source'Last or else Source (Position) /= '"' then
               return;
            end if;
            Position := Position + 1;

            while Position <= Source'Last and then not Failed loop
               if Source (Position) = '"' then
                  Position := Position + 1;
                  Report.Status := Scan_OK;
                  return;
               elsif Source (Position) = '\' then
                  Position := Position + 1;
                  if Position > Source'Last then
                     return;
                  end if;
                  case Source (Position) is
                     when '"' | '\' | '/' =>
                        Account (1);
                        if Keep_Decoded then
                           Append (Decoded, Source (Position));
                        end if;
                        Position := Position + 1;
                     when 'b' | 'f' | 'n' | 'r' | 't' =>
                        Account (1);
                        if Keep_Decoded then
                           case Source (Position) is
                              when 'b' => Append (Decoded, ASCII.BS);
                              when 'f' => Append (Decoded, ASCII.FF);
                              when 'n' => Append (Decoded, ASCII.LF);
                              when 'r' => Append (Decoded, ASCII.CR);
                              when others => Append (Decoded, ASCII.HT);
                           end case;
                        end if;
                        Position := Position + 1;
                     when 'u' =>
                        Position := Position + 1;
                        if not Read_Hex_Quad (Unit) then
                           return;
                        end if;
                        if Unit in 16#D800# .. 16#DBFF# then
                           if Position > Source'Last
                             or else Source'Last - Position + 1 < 6
                             or else Source (Position) /= '\'
                             or else Source (Position + 1) /= 'u'
                           then
                              Fail (Invalid_UTF8);
                              return;
                           end if;
                           Position := Position + 2;
                           if not Read_Hex_Quad (Low)
                             or else Low not in 16#DC00# .. 16#DFFF#
                           then
                              Fail (Invalid_UTF8);
                              return;
                           end if;
                           Unit := 16#10000#
                             + (Unit - 16#D800#) * 1_024
                             + (Low - 16#DC00#);
                        elsif Unit in 16#DC00# .. 16#DFFF# then
                           Fail (Invalid_UTF8);
                           return;
                        end if;
                        UTF8_Bytes :=
                          (if Unit <= 16#7F# then 1
                           elsif Unit <= 16#7FF# then 2
                           elsif Unit <= 16#FFFF# then 3
                           else 4);
                        Account (UTF8_Bytes);
                        if Keep_Decoded then
                           Append_Scalar (Unit, Decoded);
                        end if;
                     when others =>
                        return;
                  end case;
               elsif Character'Pos (Source (Position)) < 16#20# then
                  return;
               else
                  declare
                     Start : constant Natural := Position;
                  begin
                     if not Consume_UTF8 (UTF8_Bytes) then
                        Fail (Invalid_UTF8);
                        return;
                     end if;
                     Account (UTF8_Bytes);
                     if Keep_Decoded then
                        Append
                          (Decoded,
                           Source (Start .. Start + UTF8_Bytes - 1));
                     end if;
                  end;
               end if;
            end loop;
         end Parse_String;

         procedure Count_Node is
            Result : constant Stabbypossum_JSON_Lexical_Helpers.Counter_Result :=
              Stabbypossum_JSON_Lexical_Helpers.Enter_JSON_Value
                (Report.Node_Count);
         begin
            if Result.Allowed then
               Report.Node_Count := Result.Value;
            else
               Fail (Node_Limit_Exceeded);
            end if;
         end Count_Node;

         procedure Enter_Container is
            Result : constant Stabbypossum_JSON_Lexical_Helpers.Counter_Result :=
              Stabbypossum_JSON_Lexical_Helpers.Enter_Container (Depth);
         begin
            if Result.Allowed then
               Depth := Result.Value;
               Report.Maximum_Depth := Natural'Max
                 (Report.Maximum_Depth, Depth);
            else
               Fail (Depth_Limit_Exceeded);
            end if;
         end Enter_Container;

         procedure Parse_Value
           (Context        : Object_Context;
            Body_Base64    : Boolean := False);

         procedure Parse_Number is
         begin
            if Source (Position) = '-' then
               Position := Position + 1;
               if Position > Source'Last then
                  return;
               end if;
            end if;

            if Source (Position) = '0' then
               Position := Position + 1;
               if Position <= Source'Last
                 and then Source (Position) in '0' .. '9'
               then
                  return;
               end if;
            elsif Source (Position) in '1' .. '9' then
               while Position <= Source'Last
                 and then Source (Position) in '0' .. '9'
               loop
                  Position := Position + 1;
               end loop;
            else
               return;
            end if;

            if Position <= Source'Last and then Source (Position) = '.' then
               Position := Position + 1;
               if Position > Source'Last
                 or else Source (Position) not in '0' .. '9'
               then
                  return;
               end if;
               while Position <= Source'Last
                 and then Source (Position) in '0' .. '9'
               loop
                  Position := Position + 1;
               end loop;
            end if;

            if Position <= Source'Last
              and then Source (Position) in 'e' | 'E'
            then
               Position := Position + 1;
               if Position <= Source'Last
                 and then Source (Position) in '+' | '-'
               then
                  Position := Position + 1;
               end if;
               if Position > Source'Last
                 or else Source (Position) not in '0' .. '9'
               then
                  return;
               end if;
               while Position <= Source'Last
                 and then Source (Position) in '0' .. '9'
               loop
                  Position := Position + 1;
               end loop;
            end if;
            Report.Status := Scan_OK;
         end Parse_Number;

         procedure Parse_Literal (Expected : String) is
         begin
            if Position <= Source'Last
              and then Source'Last - Position + 1 >= Expected'Length
              and then Source
                (Position .. Position + Expected'Length - 1) = Expected
            then
               Position := Position + Expected'Length;
               Report.Status := Scan_OK;
            end if;
         end Parse_Literal;

         procedure Parse_Array is
            Entries : Natural := 0;
            Counted : Stabbypossum_JSON_Lexical_Helpers.Counter_Result;
         begin
            Enter_Container;
            if Failed then
               return;
            end if;
            Position := Position + 1;
            Skip_Whitespace;
            if Position <= Source'Last and then Source (Position) = ']' then
               Position := Position + 1;
               Depth := Depth - 1;
               Report.Status := Scan_OK;
               return;
            end if;

            loop
               Counted := Stabbypossum_JSON_Lexical_Helpers.Add_Container_Entry
                 (Stabbypossum_JSON_Lexical_Helpers.Array_Container, Entries);
               if not Counted.Allowed then
                  Fail (Array_Limit_Exceeded);
                  return;
               end if;
               Entries := Counted.Value;
               Report.Status := Invalid_JSON;
               Parse_Value (Other_Object);
               if Report.Status /= Scan_OK then
                  return;
               end if;
               Skip_Whitespace;
               if Position > Source'Last then
                  Report.Status := Invalid_JSON;
                  return;
               elsif Source (Position) = ']' then
                  Position := Position + 1;
                  Depth := Depth - 1;
                  return;
               elsif Source (Position) /= ',' then
                  Report.Status := Invalid_JSON;
                  return;
               end if;
               Position := Position + 1;
               Skip_Whitespace;
               if Position > Source'Last or else Source (Position) = ']' then
                  Report.Status := Invalid_JSON;
                  return;
               end if;
            end loop;
         end Parse_Array;

         procedure Parse_Object_Value (Context : Object_Context) is
            Names   : Name_Sets.Set;
            Entries : Natural := 0;
            Counted : Stabbypossum_JSON_Lexical_Helpers.Counter_Result;
            Name    : Unbounded_String;
            Value_Context : Object_Context;
         begin
            Enter_Container;
            if Failed then
               return;
            end if;
            Position := Position + 1;
            Skip_Whitespace;
            if Position <= Source'Last and then Source (Position) = '}' then
               Position := Position + 1;
               Depth := Depth - 1;
               Report.Status := Scan_OK;
               return;
            end if;

            loop
               Counted := Stabbypossum_JSON_Lexical_Helpers.Add_Container_Entry
                 (Stabbypossum_JSON_Lexical_Helpers.Object_Container, Entries);
               if not Counted.Allowed then
                  Fail (Member_Limit_Exceeded);
                  return;
               end if;
               Entries := Counted.Value;
               Report.Status := Invalid_JSON;
               Parse_String
                 (Stabbypossum_JSON_Lexical_Helpers.Member_Name_String,
                  True, Name);
               if Failed or else Report.Status /= Scan_OK then
                  return;
               elsif Names.Contains (To_String (Name)) then
                  Fail (Duplicate_Key);
                  return;
               end if;
               Names.Include (To_String (Name));
               Skip_Whitespace;
               if Position > Source'Last or else Source (Position) /= ':' then
                  Report.Status := Invalid_JSON;
                  return;
               end if;
               Position := Position + 1;
               Skip_Whitespace;
               Value_Context :=
                 (if Context = Root_Object and then To_String (Name) = "raw"
                  then Acquired_Raw_Object
                  else Other_Object);
               Report.Status := Invalid_JSON;
               Parse_Value
                 (Context     => Value_Context,
                  Body_Base64 =>
                    Context = Acquired_Raw_Object
                    and then To_String (Name) = "body_base64");
               if Report.Status /= Scan_OK then
                  return;
               end if;
               Skip_Whitespace;
               if Position > Source'Last then
                  Report.Status := Invalid_JSON;
                  return;
               elsif Source (Position) = '}' then
                  Position := Position + 1;
                  Depth := Depth - 1;
                  return;
               elsif Source (Position) /= ',' then
                  Report.Status := Invalid_JSON;
                  return;
               end if;
               Position := Position + 1;
               Skip_Whitespace;
               if Position > Source'Last or else Source (Position) = '}' then
                  Report.Status := Invalid_JSON;
                  return;
               end if;
            end loop;
         end Parse_Object_Value;

         procedure Parse_Value
           (Context        : Object_Context;
            Body_Base64    : Boolean := False)
         is
            Ignored : Unbounded_String;
         begin
            Report.Status := Invalid_JSON;
            Skip_Whitespace;
            if Position > Source'Last then
               return;
            end if;
            Count_Node;
            if Failed then
               return;
            end if;

            case Source (Position) is
               when '{' =>
                  --  The larger string allowance belongs only to the exact
                  --  scalar at root.raw.body_base64.  If that member has the
                  --  wrong type, do not let the exception leak into a nested
                  --  object that merely repeats the same member name.
                  Parse_Object_Value
                    (if Body_Base64 then Other_Object else Context);
               when '[' =>
                  Parse_Array;
               when '"' =>
                  Parse_String
                    ((if Body_Base64 then
                         Stabbypossum_JSON_Lexical_Helpers
                           .Acquired_Body_Base64_String
                      else Stabbypossum_JSON_Lexical_Helpers
                        .Ordinary_Value_String),
                     False, Ignored);
                  if not Failed
                    and then Position > Source'First
                    and then Source (Position - 1) = '"'
                  then
                     Report.Status := Scan_OK;
                  end if;
               when '-' | '0' .. '9' =>
                  Parse_Number;
               when 't' =>
                  Parse_Literal ("true");
               when 'f' =>
                  Parse_Literal ("false");
               when 'n' =>
                  Parse_Literal ("null");
               when others =>
                  null;
            end case;
         end Parse_Value;
      begin
         if not Valid_UTF8_Input then
            Report.Status := Invalid_UTF8;
            return Report;
         end if;

         --  UTF-8 BOM is forbidden for both profiles.
         if Source'Length >= 3
           and then Character'Pos (Source (1)) = 16#EF#
           and then Character'Pos (Source (2)) = 16#BB#
           and then Character'Pos (Source (3)) = 16#BF#
         then
            Report.Status := Invalid_UTF8;
            return Report;
         end if;

         if Profile = ActivityPub_Document then
            Skip_Whitespace;
         end if;
         if Position > Source'Last or else Source (Position) /= '{' then
            Report.Status := Invalid_Root;
            return Report;
         end if;
         Parse_Value (Root_Object);
         if Report.Status /= Scan_OK then
            return Report;
         end if;

         if Profile = ActivityPub_Document then
            Skip_Whitespace;
            if Position <= Source'Last then
               Report.Status := Invalid_JSON;
            end if;
         elsif Position = Source'Last + 1 then
            null;
         elsif Position = Source'Last and then Source (Position) = ASCII.LF then
            null;
         else
            Report.Status := Invalid_JSON;
         end if;
         return Report;
      end;
   exception
      when Constraint_Error | Storage_Error =>
         --  An unexpected scanner/resource failure is not evidence that the
         --  durable input is malformed.  The caller must treat it as a
         --  temporary/internal failure, never quarantine it as bad JSON.
         Report.Status := Scan_Internal_Error;
         return Report;
   end Scan_Object;
end Stabbypossum_JSON_Lexical_Boundary;
