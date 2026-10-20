with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Fixed;

package body Stabbypossum_HTTP_Signature_Boundary is
   use Ada.Strings.Unbounded;

   package Name_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   function Is_OWS (Ch : Character) return Boolean is
     (Ch = ' ' or else Ch = ASCII.HT);

   function Is_TChar (Ch : Character) return Boolean is
     (Ch in '0' .. '9'
      or else Ch in 'A' .. 'Z'
      or else Ch in 'a' .. 'z'
      or else Ch in '!' | '#' | '$' | '%' | '&' | ''' | '*'
                  | '+' | '-' | '.' | '^' | '_' | '`' | '|' | '~');

   function Seen
     (Names : Name_Vectors.Vector;
      Name  : String) return Boolean
   is
      Lower_Name : constant String := Ada.Characters.Handling.To_Lower (Name);
   begin
      for Existing of Names loop
         if Existing = Lower_Name then
            return True;
         end if;
      end loop;
      return False;
   end Seen;

   procedure Store
     (Name   : String;
      Raw    : String;
      Value  : in out Legacy_Signature_Parameters)
   is
      Lower_Name : constant String := Ada.Characters.Handling.To_Lower (Name);
      Item : constant Text := To_Unbounded_String (Raw);
   begin
      if Lower_Name = "keyid" then
         Value.Key_ID := Item;
      elsif Lower_Name = "algorithm" then
         Value.Algorithm := Item;
      elsif Lower_Name = "headers" then
         Value.Headers := Item;
      elsif Lower_Name = "signature" then
         Value.Signature := Item;
      elsif Lower_Name = "created" then
         Value.Created := Item;
      elsif Lower_Name = "expires" then
         Value.Expires := Item;
      end if;
   end Store;

   procedure Parse_Legacy
     (Header : String;
      Value  : out Legacy_Signature_Parameters;
      Status : out Legacy_Parse_Status)
   is
      Index : Natural := Header'First;
      Names : Name_Vectors.Vector;
   begin
      Value := (others => Null_Unbounded_String);
      if Header'Length = 0 then
         Status := Legacy_Parse_Empty;
         return;
      elsif Header'Length > Max_Legacy_Header_Length then
         Status := Legacy_Parse_Too_Large;
         return;
      end if;

      while Index <= Header'Last loop
         while Index <= Header'Last and then Is_OWS (Header (Index)) loop
            Index := Index + 1;
         end loop;
         if Index > Header'Last then
            Status := Legacy_Parse_Malformed;
            return;
         end if;

         declare
            Name_First : constant Positive := Index;
         begin
            while Index <= Header'Last and then Is_TChar (Header (Index)) loop
               Index := Index + 1;
            end loop;
            if Index = Name_First then
               Status := Legacy_Parse_Malformed;
               return;
            end if;

            declare
               Name : constant String := Header (Name_First .. Index - 1);
               Parsed : Unbounded_String;
            begin
               if Ada.Characters.Handling.To_Lower (Name)
                 not in "keyid" | "algorithm" | "headers" | "signature"
                   | "created" | "expires"
               then
                  Status := Legacy_Parse_Malformed;
                  return;
               end if;
               if Seen (Names, Name) then
                  Status := Legacy_Parse_Duplicate;
                  return;
               end if;
               Names.Append (Ada.Characters.Handling.To_Lower (Name));

               while Index <= Header'Last and then Is_OWS (Header (Index)) loop
                  Index := Index + 1;
               end loop;
               if Index > Header'Last or else Header (Index) /= '=' then
                  Status := Legacy_Parse_Malformed;
                  return;
               end if;
               Index := Index + 1;
               while Index <= Header'Last and then Is_OWS (Header (Index)) loop
                  Index := Index + 1;
               end loop;
               if Index > Header'Last then
                  Status := Legacy_Parse_Malformed;
                  return;
               end if;

               if Header (Index) = '"' then
                  Index := Index + 1;
                  declare
                     Closed : Boolean := False;
                  begin
                     while Index <= Header'Last loop
                        if Header (Index) = '"' then
                           Closed := True;
                           Index := Index + 1;
                           exit;
                        elsif Header (Index) = '\' then
                           Index := Index + 1;
                           if Index > Header'Last
                             or else Header (Index) in ASCII.CR | ASCII.LF
                           then
                              Status := Legacy_Parse_Malformed;
                              return;
                           end if;
                           Append (Parsed, Header (Index));
                        elsif Header (Index) in ASCII.CR | ASCII.LF
                          or else
                            (Character'Pos (Header (Index)) < 32
                             and then Header (Index) /= ASCII.HT)
                        then
                           Status := Legacy_Parse_Malformed;
                           return;
                        else
                           Append (Parsed, Header (Index));
                        end if;
                        if Length (Parsed) > Max_Legacy_Parameter_Length then
                           Status := Legacy_Parse_Too_Large;
                           return;
                        end if;
                        Index := Index + 1;
                     end loop;
                     if not Closed then
                        Status := Legacy_Parse_Malformed;
                        return;
                     end if;
                  end;
               else
                  declare
                     Raw_First : constant Positive := Index;
                  begin
                     while Index <= Header'Last and then Header (Index) /= ',' loop
                        if Header (Index) in ASCII.CR | ASCII.LF then
                           Status := Legacy_Parse_Malformed;
                           return;
                        end if;
                        Index := Index + 1;
                     end loop;
                     declare
                        Raw : constant String := Ada.Strings.Fixed.Trim
                          (Header (Raw_First .. Index - 1), Ada.Strings.Both);
                     begin
                        if Raw = ""
                          or else Raw'Length > Max_Legacy_Parameter_Length
                        then
                           Status :=
                             (if Raw = "" then Legacy_Parse_Malformed
                              else Legacy_Parse_Too_Large);
                           return;
                        end if;
                        Parsed := To_Unbounded_String (Raw);
                     end;
                  end;
               end if;

               while Index <= Header'Last and then Is_OWS (Header (Index)) loop
                  Index := Index + 1;
               end loop;
               Store (Name, To_String (Parsed), Value);

               if Index <= Header'Last then
                  if Header (Index) /= ',' then
                     Status := Legacy_Parse_Malformed;
                     return;
                  end if;
                  Index := Index + 1;
                  if Index > Header'Last then
                     Status := Legacy_Parse_Malformed;
                     return;
                  end if;
               end if;
            end;
         end;
      end loop;

      Status := Legacy_Parse_OK;
   exception
      when others =>
         Value := (others => Null_Unbounded_String);
         Status := Legacy_Parse_Malformed;
   end Parse_Legacy;

   procedure Parse_Legacy_Authorization
     (Header : String;
      Value  : out Legacy_Signature_Parameters;
      Found  : out Boolean;
      Status : out Legacy_Parse_Status)
   is
      First : Natural := Header'First;
   begin
      Value := (others => Null_Unbounded_String);
      while First <= Header'Last and then Is_OWS (Header (First)) loop
         First := First + 1;
      end loop;

      if First > Header'Last or else Header'Last - First + 1 < 9
        or else Ada.Characters.Handling.To_Lower
          (Header (First .. First + 8)) /= "signature"
        or else
          (First + 9 <= Header'Last
           and then not Is_OWS (Header (First + 9)))
      then
         Found := False;
         Status := Legacy_Parse_Empty;
         return;
      end if;

      Found := True;
      First := First + 9;
      while First <= Header'Last and then Is_OWS (Header (First)) loop
         First := First + 1;
      end loop;
      if First > Header'Last then
         Status := Legacy_Parse_Malformed;
         return;
      end if;
      Parse_Legacy (Header (First .. Header'Last), Value, Status);
   end Parse_Legacy_Authorization;
end Stabbypossum_HTTP_Signature_Boundary;
