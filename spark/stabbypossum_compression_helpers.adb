with Stabbypossum_HTTP_Helpers;
with Stabbypossum_String_Helpers;
with Stabbypossum_URL_Helpers;
with Ada.Characters.Handling;

package body Stabbypossum_Compression_Helpers
  with SPARK_Mode
is
   function Accepts_GZip (Value : String) return Boolean is
      Cursor : Positive;
      Wildcard : Boolean := False;
      function Trim (Text : String) return String is
        (Stabbypossum_String_Helpers.Trim_OWS (Text))
        with Post => Trim'Result'First = 1
          and then Trim'Result'Length <= Text'Length;
      function Enabled (Quality : String) return Boolean is
         Nonzero : Boolean := False;
      begin
         if Quality = "1" then return True;
         elsif Quality = "0" then return False;
         elsif Quality'Length not in 2 .. 5 then return False;
         elsif Quality (Quality'First) not in '0' | '1'
           or else Quality (Quality'First + 1) /= '.'
         then
            return False;
         end if;
         for Index in Quality'Range loop
            if Index - Quality'First >= 2 then
               if Quality (Index) not in '0' .. '9' then return False; end if;
               if Quality (Index) /= '0' then Nonzero := True; end if;
            end if;
         end loop;
         return (if Quality (Quality'First) = '1' then not Nonzero else Nonzero);
      end Enabled;
   begin
      if Value'Length = 0 then return False; end if;
      Cursor := Value'First;
      while Cursor <= Value'Last loop
         pragma Loop_Invariant (Cursor in Value'Range);
         declare
            Comma : constant Natural
              := Stabbypossum_URL_Helpers.Find_First_Char (Value (Cursor .. Value'Last),
              ',');
            Last : constant Natural := (if Comma = 0 then Value'Last else Comma - 1);
            Part : constant String := Trim (Value (Cursor .. Last));
            Semi : constant Natural := Stabbypossum_URL_Helpers.Find_First_Char (Part, ';');
            Coding : constant String := Ada.Characters.Handling.To_Lower
              (Trim (if Semi = 0 then Part else Part (Part'First .. Semi - 1)));
            Parameter : constant String :=
              (if Semi = 0 or else Semi = Part'Last then ""
               else Trim (Part (Semi + 1 .. Part'Last)));
            Allowed : constant Boolean :=
              (if Semi = 0 then True
               elsif Parameter'Length < 2 then False
               elsif Ada.Characters.Handling.To_Lower (Parameter (1 .. 2)) /= "q=" then False
               else Enabled (Trim (Parameter (3 .. Parameter'Last))));
         begin
            if Coding = "gzip" then return Allowed;
            elsif Coding = "*" then Wildcard := Allowed;
            end if;
            exit when Comma = 0 or else Comma = Value'Last;
            Cursor := Comma + 1;
         end;
      end loop;
      return Wildcard;
   end Accepts_GZip;
   function Lower_ASCII (Ch : Character) return Character is
   begin
      if Ch in 'A' .. 'Z' then
         return Character'Val
           (Character'Pos (Ch) - Character'Pos ('A') + Character'Pos ('a'));
      end if;

      return Ch;
   end Lower_ASCII;

   function Is_Compressible_Content_Type
     (Content_Type : String) return Boolean
   is
   begin
      return
        Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "text/html")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "text/plain")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "text/css")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "text/xml")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "application/json")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "application/ld+json")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "application/activity+json")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "application/javascript")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "application/xml")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "application/rss+xml")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "application/atom+xml")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Content_Type, "image/svg+xml");
   end Is_Compressible_Content_Type;

   function Token_Matches
     (Value       : String;
      Token       : String;
      First_Index : Positive;
      Last_Index  : Positive) return Boolean
   is
      First       : Natural := First_Index;
      Last        : Natural := Last_Index;
      Token_Index : Integer := Token'First;
   begin
      if Token'Length = 0
        or else First_Index not in Value'Range
        or else Last_Index not in Value'Range
        or else First_Index > Last_Index
      then
         return False;
      end if;

      while First <= Last
        and then Value (First) in ' ' | ASCII.HT
      loop
         pragma Loop_Invariant (First in Value'Range);
         if First = Natural'Last then
            return False;
         end if;
         First := First + 1;
      end loop;

      while Last >= First
        and then Value (Last) in ' ' | ASCII.HT
      loop
         pragma Loop_Invariant (Last in Value'Range);
         Last := Last - 1;
      end loop;

      if First > Last or else Last - First + 1 /= Token'Length then
         return False;
      end if;

      for Value_Index in First .. Last loop
         pragma Loop_Invariant (Token_Index in Token'Range);
         pragma Loop_Invariant
           (Token_Index = Token'First + (Value_Index - First));

         if Lower_ASCII (Value (Value_Index)) /=
           Lower_ASCII (Token (Token_Index))
         then
            return False;
         end if;

         if Value_Index < Last then
            Token_Index := Token_Index + 1;
         end if;
      end loop;

      return True;
   end Token_Matches;

   function Header_Contains_Token
     (Value : String;
      Token : String) return Boolean
   is
      Item_First : Positive;
   begin
      if Value'Length = 0 or else Token'Length = 0 then
         return False;
      end if;

      Item_First := Value'First;
      for Index in Value'Range loop
         pragma Loop_Invariant (Item_First in Value'Range);
         pragma Loop_Invariant (Item_First <= Index);

         if Value (Index) = ',' then
            if Index > Item_First
              and then Token_Matches
                (Value, Token, Item_First, Index - 1)
            then
               return True;
            end if;

            if Index < Value'Last then
               Item_First := Index + 1;
            end if;
         end if;
      end loop;

      return Token_Matches (Value, Token, Item_First, Value'Last);
   end Header_Contains_Token;
end Stabbypossum_Compression_Helpers;
