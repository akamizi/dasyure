package body Dasyure_String_Helpers
  with SPARK_Mode
is
   function Trim_OWS (Value : String) return String is
      First : Integer := Value'First;
      Last : Integer := Value'Last;
   begin
      if Value'Length = 0 then return ""; end if;
      while Value (First) in ' ' | ASCII.HT loop
         pragma Loop_Invariant (First in Value'Range);
         pragma Loop_Invariant (Last = Value'Last);
         if First = Last then return ""; end if;
         First := First + 1;
      end loop;
      while Value (Last) in ' ' | ASCII.HT loop
         pragma Loop_Invariant (First in Value'Range);
         pragma Loop_Invariant (Last in First .. Value'Last);
         exit when Last = First;
         Last := Last - 1;
      end loop;
      declare
         Length : constant Natural := Last - First + 1;
         Result : constant String (1 .. Length) := Value (First .. Last);
      begin
         return Result;
      end;
   end Trim_OWS;
   function Starts_With (Value, Prefix : String) return Boolean is
      Value_Index : Integer := Value'First;
   begin
      if Prefix'Length = 0 then
         return True;
      elsif Prefix'Length > Value'Length then
         return False;
      end if;

      for Prefix_Index in Prefix'Range loop
         pragma Loop_Invariant (Value_Index in Value'Range);
         pragma Loop_Invariant
           (Value_Index = Value'First + (Prefix_Index - Prefix'First));
         pragma Loop_Invariant
           (if Prefix_Index > Prefix'First then
              (for all Seen in Prefix'First .. Prefix_Index - 1 =>
                 Value (Value'First + (Seen - Prefix'First))
                 = Prefix (Seen)));

         if Value (Value_Index) /= Prefix (Prefix_Index) then
            return False;
         end if;

         if Prefix_Index < Prefix'Last then
            if Value_Index = Value'Last then
               return False;
            end if;

            Value_Index := Value_Index + 1;
         end if;
      end loop;

      return True;
   end Starts_With;

   function Ends_With (Value, Suffix : String) return Boolean is
   begin
      if Suffix'Length = 0 then
         return True;
      elsif Suffix'Length > Value'Length then
         return False;
      end if;

      declare
         Tail_First : constant Positive :=
           Value'Last - Suffix'Length + 1;
      begin
         pragma Assert (Tail_First in Value'Range);

         return Starts_With (Value (Tail_First .. Value'Last), Suffix);
      end;
   end Ends_With;

   function Same_ASCII_Case_Insensitive
     (Left  : Character;
      Right : Character) return Boolean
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

   function Starts_With_ASCII_Case_Insensitive
     (Value, Prefix : String) return Boolean
   is
      Value_Index : Integer := Value'First;
   begin
      if Prefix'Length = 0 then
         return True;
      elsif Prefix'Length > Value'Length then
         return False;
      end if;

      for Prefix_Index in Prefix'Range loop
         pragma Loop_Invariant (Value_Index in Value'Range);
         pragma Loop_Invariant
           (Value_Index = Value'First + (Prefix_Index - Prefix'First));

         if not Same_ASCII_Case_Insensitive
           (Value (Value_Index), Prefix (Prefix_Index))
         then
            return False;
         end if;

         if Prefix_Index < Prefix'Last then
            if Value_Index = Value'Last then
               return False;
            end if;

            Value_Index := Value_Index + 1;
         end if;
      end loop;

      return True;
   end Starts_With_ASCII_Case_Insensitive;

   function Ends_With_ASCII_Case_Insensitive
     (Value, Suffix : String) return Boolean
   is
   begin
      if Suffix'Length = 0 then
         return True;
      elsif Suffix'Length > Value'Length then
         return False;
      end if;

      declare
         Tail_First : constant Positive :=
           Value'Last - Suffix'Length + 1;
      begin
         pragma Assert (Tail_First in Value'Range);

         return Starts_With_ASCII_Case_Insensitive
           (Value (Tail_First .. Value'Last), Suffix);
      end;
   end Ends_With_ASCII_Case_Insensitive;

   function Contains_ASCII_Case_Insensitive
     (Value, Token : String) return Boolean
   is
      Last_Start : Natural;
      Matches    : Boolean;
   begin
      if Value'Length = 0 or else Token'Length = 0 then
         return False;
      end if;

      if Token'Length > Value'Length then
         return False;
      end if;

      Last_Start := Value'Last - Token'Length + 1;

      for Index in Value'First .. Last_Start loop
         Matches := True;

         for Offset in 0 .. Token'Length - 1 loop
            if not Same_ASCII_Case_Insensitive
              (Value (Index + Offset), Token (Token'First + Offset))
            then
               Matches := False;
               exit;
            end if;
         end loop;

         if Matches then
            return True;
         end if;
      end loop;

      return False;
   end Contains_ASCII_Case_Insensitive;

   function Is_HTTP_URL (Value : String) return Boolean is
   begin
      return Starts_With (Value, "https://")
        or else Starts_With (Value, "http://");
   end Is_HTTP_URL;

   function Is_Safe_Href_Scheme (Value : String) return Boolean is
      Seen_Slash : Boolean := False;
   begin
      if Is_HTTP_URL (Value) then
         return True;
      end if;

      if Value'Length >= 2
        and then Value (Value'First) = '/'
        and then Value (Value'First + 1) = '/'
      then
         return False;
      end if;

      for Index in Value'Range loop
         if Value (Index) = ':' and then not Seen_Slash then
            return False;
         end if;

         if Value (Index) = '/' then
            Seen_Slash := True;
         end if;

         pragma Loop_Invariant
           (Seen_Slash =
              (for some Slash in Value'First .. Index => Value (Slash) = '/'));
         pragma Loop_Invariant
           (for all K in Value'First .. Index =>
              (if Value (K) = ':' then
                 (for some Slash in Value'First .. K - 1 =>
                    Value (Slash) = '/')));
      end loop;

      return True;
   end Is_Safe_Href_Scheme;

   function Is_Present (Value : String) return Boolean is
   begin
      return Value'Length > 0;
   end Is_Present;

   function Is_Hex_Character (Ch : Character) return Boolean is
   begin
      return Ch in '0' .. '9'
        or else Ch in 'a' .. 'f'
        or else Ch in 'A' .. 'F';
   end Is_Hex_Character;

   function Hex_Value (Ch : Character) return Integer is
   begin
      if Ch in '0' .. '9' then
         return Character'Pos (Ch) - Character'Pos ('0');
      elsif Ch in 'a' .. 'f' then
         return Character'Pos (Ch) - Character'Pos ('a') + 10;
      elsif Ch in 'A' .. 'F' then
         return Character'Pos (Ch) - Character'Pos ('A') + 10;
      end if;

      return -1;
   end Hex_Value;

   function Is_Hex_String (Value : String) return Boolean is
   begin
      if Value'Length = 0 then
         return False;
      end if;

      for Index in Value'Range loop
         if not Is_Hex_Character (Value (Index)) then
            return False;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index =>
              Is_Hex_Character (Value (Seen)));
      end loop;

      return True;
   end Is_Hex_String;

   function Is_Hex_MD5 (Value : String) return Boolean is
   begin
      return Value'Length = 32 and then Is_Hex_String (Value);
   end Is_Hex_MD5;

   function Is_Hashtag_Character (Ch : Character) return Boolean is
   begin
      return Ch in 'A' .. 'Z'
        or else Ch in 'a' .. 'z'
        or else Ch in '0' .. '9'
        or else Ch = '_';
   end Is_Hashtag_Character;

   function Is_Mention_Host_Character (Ch : Character) return Boolean is
   begin
      return Ch in 'A' .. 'Z'
        or else Ch in 'a' .. 'z'
        or else Ch in '0' .. '9'
        or else Ch = '.'
        or else Ch = '-';
   end Is_Mention_Host_Character;

   function Mention_User_Last (Value : String; First : Positive) return Positive
   is
      Plain : Positive := First;
      Last  : Positive;
   begin
      while Plain < Value'Last
        and then Is_Hashtag_Character (Value (Plain + 1))
      loop
         Plain := Plain + 1;
         pragma Loop_Invariant (Plain in First .. Value'Last);
         pragma Loop_Invariant
           (for all Index in First .. Plain =>
              Is_Hashtag_Character (Value (Index)));
         pragma Loop_Variant (Increases => Plain);
      end loop;

      Last := Plain;
      while Last < Value'Last
        and then
          (Is_Hashtag_Character (Value (Last + 1))
           or else Value (Last + 1) in '.' | '-')
      loop
         Last := Last + 1;
         pragma Loop_Invariant (Last in Plain .. Value'Last);
         pragma Loop_Invariant
           (for all Index in First .. Last =>
              Is_Hashtag_Character (Value (Index))
              or else Value (Index) in '.' | '-');
         pragma Loop_Variant (Increases => Last);
      end loop;

      if Is_Hashtag_Character (Value (Last))
        and then Last < Value'Last - 1
        and then Value (Last + 1) = '@'
        and then Is_Mention_Host_Character (Value (Last + 2))
      then
         return Last;
      end if;
      return Plain;
   end Mention_User_Last;

   function Has_Non_ASCII (Value : String) return Boolean is
   begin
      for Index in Value'Range loop
         if Character'Pos (Value (Index)) > 127 then
            return True;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index =>
              Character'Pos (Value (Seen)) <= 127);
      end loop;

      return False;
   end Has_Non_ASCII;

   function Strip_Leading_Hashes (Value : String) return String is
   begin
      if Value'Length = 0 then
         return "";
      end if;

      declare
         First : Positive := Value'First;
      begin
         pragma Assert (First in Value'Range);
         while First <= Value'Last and then Value (First) = '#' loop
            if First = Value'Last then
               return "";
            end if;

            pragma Assert (First < Value'Last);
            First := First + 1;
            pragma Loop_Invariant (First in Value'Range);
         end loop;

         return Value (First .. Value'Last);
      end;
   end Strip_Leading_Hashes;

   function Strip_Single_Leading_Hash (Value : String) return String is
   begin
      if Value'Length > 0 and then Value (Value'First) = '#' then
         return Value (Value'First + 1 .. Value'Last);
      end if;

      return Value;
   end Strip_Single_Leading_Hash;

   function Normalize_Tag (Value : String) return String is
      Bare : constant String := Strip_Leading_Hashes (Value);
   begin
      if Bare'Length = 0 then
         return "";
      end if;

      return '#' & Bare;
   end Normalize_Tag;

   function Strip_Leading_Tag_Marks (Value : String) return String is
   begin
      if Value'Length = 0 then
         return "";
      end if;

      declare
         First : Positive := Value'First;
      begin
         pragma Assert (First in Value'Range);
         while First <= Value'Last
           and then (Value (First) = '#' or else Value (First) = '@')
         loop
            if First = Value'Last then
               return "";
            end if;

            pragma Assert (First < Value'Last);
            First := First + 1;
            pragma Loop_Invariant (First in Value'Range);
         end loop;

         return Value (First .. Value'Last);
      end;
   end Strip_Leading_Tag_Marks;

   function Strip_Surrounding
     (Value : String;
      Mark  : Character) return String
     with
       Post =>
         Strip_Surrounding'Result'Length <= Value'Length
         and then
           (if Strip_Surrounding'Result'Length > 0 then
              Strip_Surrounding'Result (Strip_Surrounding'Result'First)
                /= Mark
              and then
                Strip_Surrounding'Result (Strip_Surrounding'Result'Last)
                /= Mark)
   is
   begin
      if Value'Length = 0 then
         return "";
      end if;

      declare
         First : Positive := Value'First;
         Last  : Natural := Value'Last;
      begin
         pragma Assert (First in Value'Range);
         while First <= Last and then Value (First) = Mark loop
            if First = Last then
               return "";
            end if;

            pragma Assert (First < Last);
            First := First + 1;
            pragma Loop_Invariant (First in Value'First .. Last);
         end loop;

         while Value (Last) = Mark loop
            pragma Loop_Invariant (Last in First .. Value'Last);
            Last := Last - 1;
         end loop;

         return Value (First .. Last);
      end;
   end Strip_Surrounding;

   function Strip_Surrounding_At_Signs (Value : String) return String is
   begin
      return Strip_Surrounding (Value, '@');
   end Strip_Surrounding_At_Signs;

   function Strip_Surrounding_Colons (Value : String) return String is
   begin
      return Strip_Surrounding (Value, ':');
   end Strip_Surrounding_Colons;

   function Strip_Query (Value : String) return String is
   begin
      for Index in Value'Range loop
         if Value (Index) = '?' then
            return Value (Value'First .. Index - 1);
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index =>
              Value (Seen) /= '?');
      end loop;

      return Value;
   end Strip_Query;

   function Media_Type_By_Ext (Value : String) return String is
      Path : constant String := Strip_Query (Value);
   begin
      if Ends_With_ASCII_Case_Insensitive (Path, ".png") then
         return "image/png";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".jpg")
        or else Ends_With_ASCII_Case_Insensitive (Path, ".jpeg")
      then
         return "image/jpeg";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".gif") then
         return "image/gif";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".webp") then
         return "image/webp";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".svg") then
         return "image/svg+xml";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".avif") then
         return "image/avif";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".mp4") then
         return "video/mp4";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".webm") then
         return "video/webm";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".mp3") then
         return "audio/mpeg";
      elsif Ends_With_ASCII_Case_Insensitive (Path, ".txt") then
         return "text/plain";
      else
         return "application/octet-stream";
      end if;
   end Media_Type_By_Ext;

   function Within_Status_Limit (Title, Text : String) return Boolean is
      Count : Natural := 0;

      procedure Add (Value : String)
        with
          Pre => Count <= Max_Status_Characters + 1,
          Post => Count <= Max_Status_Characters + 1
      is
      begin
         for Byte of Value loop
            exit when Count > Max_Status_Characters;
            pragma Loop_Invariant (Count <= Max_Status_Characters);
            if Byte not in Character'Val (16#80#) .. Character'Val (16#BF#)
            then
               Count := Count + 1;
            end if;
         end loop;
      end Add;
   begin
      Add (Title);
      Add (Text);
      return Count <= Max_Status_Characters;
   end Within_Status_Limit;
end Dasyure_String_Helpers;
