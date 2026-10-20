with Stabbypossum_String_Helpers;
package body Stabbypossum_HTTP_Signature_Helpers
  with SPARK_Mode
is
   function Same_ASCII_Case_Insensitive
     (Left, Right : Character) return Boolean
   is
   begin
      return Left = Right
        or else
          (Left in 'A' .. 'Z'
           and then Character'Val
             (Character'Pos (Left) - Character'Pos ('A')
              + Character'Pos ('a')) = Right)
        or else
          (Right in 'A' .. 'Z'
           and then Character'Val
             (Character'Pos (Right) - Character'Pos ('A')
              + Character'Pos ('a')) = Left);
   end Same_ASCII_Case_Insensitive;

   function Equal_ASCII_Case_Insensitive
     (Left, Right : String) return Boolean
   is
   begin
      if Left'Length /= Right'Length then
         return False;
      end if;

      for Offset in 0 .. Left'Length - 1 loop
         if not Same_ASCII_Case_Insensitive
           (Left (Left'First + Offset), Right (Right'First + Offset))
         then
            return False;
         end if;
      end loop;
      return True;
   end Equal_ASCII_Case_Insensitive;

   function Parse_Legacy_Algorithm
     (Value : String) return Legacy_Algorithm
   is
   begin
      if Equal_ASCII_Case_Insensitive (Value, "rsa-sha256") then
         return Legacy_RSA_SHA256;
      elsif Equal_ASCII_Case_Insensitive (Value, "hs2019") then
         return Legacy_HS2019_RSA;
      else
         return Legacy_Algorithm_Unsupported;
      end if;
   end Parse_Legacy_Algorithm;

   function Is_TChar (Ch : Character) return Boolean is
   begin
      return Ch in '0' .. '9'
        or else Ch in 'A' .. 'Z'
        or else Ch in 'a' .. 'z'
        or else Ch in '!' | '#' | '$' | '%' | '&' | ''' | '*'
                    | '+' | '-' | '.' | '^' | '_' | '`' | '|' | '~';
   end Is_TChar;

   function Is_HTTP_Field_Name (Value : String) return Boolean is
   begin
      if Value'Length = 0 then
         return False;
      end if;

      for Index in Value'Range loop
         if not Is_TChar (Value (Index)) then
            return False;
         end if;
      end loop;
      return True;
   end Is_HTTP_Field_Name;

   function Is_Legacy_Component_Name (Value : String) return Boolean is
   begin
      return Is_HTTP_Field_Name (Value)
        or else Equal_ASCII_Case_Insensitive (Value, "(request-target)")
        or else Equal_ASCII_Case_Insensitive (Value, "(created)")
        or else Equal_ASCII_Case_Insensitive (Value, "(expires)");
   end Is_Legacy_Component_Name;

   function Token_Seen_Before
     (Headers            : String;
      Token_First_Offset : Natural;
      Token_Last_Offset  : Natural) return Boolean
   with
     Pre =>
       Headers'Length > 0
       and then Token_First_Offset <= Token_Last_Offset
       and then Token_Last_Offset < Headers'Length
   is
      Scan : Natural := 0;
   begin
      while Scan < Token_First_Offset loop
         while Scan < Token_First_Offset
           and then Headers (Headers'First + Scan) = ' '
         loop
            Scan := Scan + 1;
         end loop;
         exit when Scan >= Token_First_Offset;

         declare
            Earlier_First : constant Natural := Scan;
         begin
            while Scan < Token_First_Offset
              and then Headers (Headers'First + Scan) /= ' '
            loop
               Scan := Scan + 1;
            end loop;
            if Scan - Earlier_First =
              Token_Last_Offset - Token_First_Offset + 1
            then
               declare
                  Equal : Boolean := True;
               begin
                  for Offset in 0 .. Scan - Earlier_First - 1 loop
                     if not Same_ASCII_Case_Insensitive
                       (Headers (Headers'First + Earlier_First + Offset),
                        Headers (Headers'First + Token_First_Offset + Offset))
                     then
                        Equal := False;
                     end if;
                  end loop;
                  if Equal then
                     return True;
                  end if;
               end;
            end if;
         end;
      end loop;
      return False;
   end Token_Seen_Before;

   function Legacy_Component_List_Valid
     (Provided_Headers : String) return Boolean
   is
      Cursor : Natural := 0;
   begin
      if Provided_Headers'Length = 0 then
         return False;
      end if;

      while Cursor < Provided_Headers'Length loop
         while Cursor < Provided_Headers'Length
           and then Provided_Headers (Provided_Headers'First + Cursor) = ' '
         loop
            Cursor := Cursor + 1;
         end loop;
         exit when Cursor = Provided_Headers'Length;

         declare
            First_Offset : constant Natural := Cursor;
         begin
            while Cursor < Provided_Headers'Length
              and then Provided_Headers
                (Provided_Headers'First + Cursor) /= ' '
            loop
               pragma Loop_Invariant (Cursor >= First_Offset);
               if Provided_Headers (Provided_Headers'First + Cursor)
                 in ASCII.HT | ASCII.CR | ASCII.LF
               then
                  return False;
               end if;
               Cursor := Cursor + 1;
            end loop;

            if Cursor = First_Offset then
               return False;
            end if;
            pragma Assert (First_Offset < Cursor);

            if not Is_Legacy_Component_Name
              (Provided_Headers
                 (Provided_Headers'First + First_Offset
                  .. Provided_Headers'First + (Cursor - 1)))
              or else Token_Seen_Before
                (Provided_Headers, First_Offset, Cursor - 1)
            then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Legacy_Component_List_Valid;

   function Legacy_Headers_Include_Required
     (Provided_Headers : String;
      Method           : String) return Boolean
   is
      Padded : constant String := " " & Provided_Headers & " ";
      Is_POST : constant Boolean :=
        Equal_ASCII_Case_Insensitive (Method, "POST");
   begin
      return Legacy_Component_List_Valid (Provided_Headers)
        and then Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
          (Padded, " (request-target) ")
        and then Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
          (Padded, " host ")
        and then Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
          (Padded, " date ")
        and then
          (not Is_POST
           or else Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
             (Padded, " digest "));
   end Legacy_Headers_Include_Required;

   function Content_Length_Consistent
     (Raw_Header     : String;
      Parsed_Length  : Natural;
      Buffered_Size  : Natural;
      Payload_Length : Natural) return Boolean
   is
      Value : Natural := 0;
   begin
      if Raw_Header'Length = 0 then
         return False;
      end if;

      for Index in Raw_Header'Range loop
         if Raw_Header (Index) not in '0' .. '9' then
            return False;
         end if;
         declare
            Digit : constant Natural :=
              Character'Pos (Raw_Header (Index)) - Character'Pos ('0');
         begin
            if Value > (Natural'Last - Digit) / 10 then
               return False;
            end if;
            Value := Value * 10 + Digit;
         end;
      end loop;

      return Value = Parsed_Length
        and then Value = Buffered_Size
        and then Value = Payload_Length;
   end Content_Length_Consistent;

   function Modern_Algorithm_Supported (Value : String) return Boolean is
   begin
      return Value = "" or else Value = "rsa-v1_5-sha256";
   end Modern_Algorithm_Supported;

   function Modern_Request_Coverage_Valid
     (Has_Method     : Boolean;
      Has_Authority  : Boolean;
      Has_Path       : Boolean;
      Has_Target_URI : Boolean;
      Has_Digest     : Boolean) return Boolean
   is
   begin
      return Has_Method
        and then Has_Digest
        and then
          (Has_Target_URI or else (Has_Authority and then Has_Path));
   end Modern_Request_Coverage_Valid;

   function Modern_Component_Name_Valid (Value : String) return Boolean is
   begin
      if Value'Length = 0 then
         return False;
      elsif Value (Value'First) = '@' then
         return Value = "@method"
           or else Value = "@target-uri"
           or else Value = "@authority"
           or else Value = "@scheme"
           or else Value = "@request-target"
           or else Value = "@path"
           or else Value = "@query"
           or else Value = "@query-param";
      end if;

      if not Is_HTTP_Field_Name (Value) then
         return False;
      end if;
      for Index in Value'Range loop
         if Value (Index) in 'A' .. 'Z' then
            return False;
         end if;
      end loop;
      return True;
   end Modern_Component_Name_Valid;

   function Modern_Component_Parameters_Supported
     (Name     : String;
      Has_Req  : Boolean;
      Req      : Boolean;
      Has_Tr   : Boolean;
      Tr       : Boolean;
      Has_SF   : Boolean;
      SF       : Boolean;
      Has_BS   : Boolean;
      BS       : Boolean;
      Has_Key  : Boolean;
      Has_Name : Boolean) return Boolean
   is
      pragma Unreferenced (Req, Tr, SF, BS);
   begin
      --  Stabbypossum verifies inbound requests, not responses or trailers. Its
      --  HTTP boundary exposes combined ordinary field values but not the raw
      --  per-line representation needed to implement bs/sf/key without
      --  guessing. Reject those contexts explicitly. @query-param is the only
      --  request derived component with a registered parameter here.
      return not Has_Req
        and then not Has_Tr
        and then not Has_SF
        and then not Has_BS
        and then not Has_Key
        and then (Has_Name = (Name = "@query-param"));
   end Modern_Component_Parameters_Supported;

   function Signing_String
     (Lowercase_Method : String;
      Request_Target   : String;
      Host             : String;
      Digest           : String;
      HTTP_Date        : String) return String
   is
   begin
      return "(request-target): "
        & Lowercase_Method & " " & Request_Target & ASCII.LF
        & "host: " & Host & ASCII.LF
        & "digest: " & Digest & ASCII.LF
        & "date: " & HTTP_Date;
   end Signing_String;

   function Signature_Header_Value
     (Key_ID    : String;
      Signature : String) return String
   is
   begin
      return "keyId=""" & Key_ID & ""","
        & "algorithm=""rsa-sha256"","
        & "headers=""" & Signed_Headers & ""","
        & "signature=""" & Signature & """";
   end Signature_Header_Value;

   function Headers_Include_Required
     (Provided_Headers : String) return Boolean
   is
      Padded : constant String := " " & Provided_Headers & " ";
   begin
      return Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
               (Padded, " (request-target) ")
        and then Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
                   (Padded, " host ")
        and then Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
                   (Padded, " digest ")
        and then Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
                   (Padded, " date ");
   end Headers_Include_Required;
end Stabbypossum_HTTP_Signature_Helpers;
