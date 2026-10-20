
package body Stabbypossum_Emoji_Helpers
  with SPARK_Mode
is
   function Is_Shortcode_Character (Value : Character) return Boolean is
     (Value in 'a' .. 'z'
      or else Value in 'A' .. 'Z'
      or else Value in '0' .. '9'
      or else Value = '_');

   function ASCII_Lower (Value : Character) return Character is
     (if Value in 'A' .. 'Z'
      then Character'Val
        (Character'Pos (Value) - Character'Pos ('A') + Character'Pos ('a'))
      else Value);

   function Shortcode_Accepted (Value : String) return Boolean is
   begin
      if Value'Length < 3
        or else Value'Length > Max_Shortcode_Length + 2
        or else Value (Value'First) /= ':'
        or else Value (Value'Last) /= ':'
      then
         return False;
      end if;

      for Index in Value'First + 1 .. Value'Last - 1 loop
         if not Is_Shortcode_Character (Value (Index)) then
            return False;
         end if;
      end loop;
      return True;
   end Shortcode_Accepted;

   function Bundled_Shortcode_Accepted (Value : String) return Boolean is
   begin
      if not Shortcode_Accepted (Value) then
         return False;
      end if;

      --  The separator may be neither the first nor the last character
      --  inside the surrounding colons.
      for Index in Value'First + 2 .. Value'Last - 2 loop
         if Value (Index) = '_' then
            return True;
         end if;
      end loop;
      return False;
   end Bundled_Shortcode_Accepted;

   function Picker_Query_Accepted (Query : String) return Boolean is
   begin
      if Query'Length < Min_Picker_Query_Length
        or else Query'Length > Max_Shortcode_Length
      then
         return False;
      end if;

      for Index in Query'Range loop
         if not Is_Shortcode_Character (Query (Index)) then
            return False;
         end if;
      end loop;
      return True;
   end Picker_Query_Accepted;

   function Picker_Query_Matches_Shortcode
     (Query     : String;
      Shortcode : String) return Boolean
   is
      Semantic_First : Integer;
   begin
      if not Picker_Query_Accepted (Query)
        or else not Shortcode_Accepted (Shortcode)
      then
         return False;
      end if;

      Semantic_First := Shortcode'First + 1;
      for Index in Shortcode'First + 1 .. Shortcode'Last - 1 loop
         if Shortcode (Index) = '_'
           and then Index > Shortcode'First + 1
           and then Index < Shortcode'Last - 1
         then
            Semantic_First := Index + 1;
            exit;
         end if;
      end loop;

      if Query'Length > Shortcode'Last - Semantic_First then
         return False;
      end if;

      for Offset in 0 .. Query'Length - 1 loop
         if ASCII_Lower (Query (Query'First + Offset))
           /= ASCII_Lower (Shortcode (Semantic_First + Offset))
         then
            return False;
         end if;
      end loop;
      return True;
   end Picker_Query_Matches_Shortcode;

   function Catalog_Entry_Should_Be_Stored
     (Already_Present : Boolean;
      May_Overwrite   : Boolean) return Boolean is
   begin
      return May_Overwrite or else not Already_Present;
   end Catalog_Entry_Should_Be_Stored;

   function Picker_URL_Accepted
     (URL        : String;
      Media_Type : String) return Boolean is
   begin
      return Stabbypossum_String_Helpers.Is_HTTP_URL (URL)
        and then
          (Stabbypossum_String_Helpers.Starts_With (Media_Type, "image/")
           or else Media_Type = "application/octet-stream");
   end Picker_URL_Accepted;

end Stabbypossum_Emoji_Helpers;
