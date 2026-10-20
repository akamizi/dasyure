with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_String_Helpers;

package body Stabbypossum_Form_Helpers
  with SPARK_Mode
is
   function Is_Control_Character (Ch : Character) return Boolean is
   begin
      return Character'Pos (Ch) < 32 or else Character'Pos (Ch) = 127;
   end Is_Control_Character;

   function Is_Text_Safe
     (Value             : String;
      Max_Length        : Natural;
      Allow_Line_Breaks : Boolean := False) return Boolean
   is
   begin
      if Value'Length > Max_Length then
         return False;
      end if;

      for Index in Value'Range loop
         if Is_Control_Character (Value (Index)) then
            if not Allow_Line_Breaks then
               return False;
            elsif Value (Index) /= ASCII.LF
              and then Value (Index) /= ASCII.CR
              and then Value (Index) /= ASCII.HT
            then
               return False;
            end if;
         end if;
      end loop;

      return True;
   end Is_Text_Safe;

   function Is_Profile_URL_Safe (Value : String) return Boolean is
   begin
      if Value = "" then
         return True;
      end if;

      if Value'Length > Max_URL_Length then
         return False;
      end if;

      if Stabbypossum_String_Helpers.Starts_With (Value, "/") then
         return not Stabbypossum_HTTP_Out_Helpers.Has_Unsafe_URL_Character (Value)
           and then
             not Stabbypossum_HTTP_Out_Helpers.Has_Dangerous_Percent_Encoding
               (Value)
           and then not Stabbypossum_HTTP_Out_Helpers.Has_Path_Traversal
             ("https://local.invalid" & Value);
      end if;

      return Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (Value);
   end Is_Profile_URL_Safe;

   function Is_Image_Filename_Safe (Value : String) return Boolean is
   begin
      if Value = "" or else Value'Length > 255 then
         return False;
      end if;

      for Index in Value'Range loop
         if Is_Control_Character (Value (Index))
           or else Value (Index) = '/'
           or else Value (Index) = '\'
           or else Value (Index) = ':'
         then
            return False;
         end if;
      end loop;

      return Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Value, ".jpg")
        or else Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Value, ".jpeg")
        or else Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Value, ".png")
        or else Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Value, ".gif")
        or else Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Value, ".webp");
   end Is_Image_Filename_Safe;

   function Is_Status_Media_Filename_Safe (Value : String) return Boolean is
   begin
      if Is_Image_Filename_Safe (Value) then
         return True;
      end if;

      if Value = "" or else Value'Length > 255 then
         return False;
      end if;

      for Index in Value'Range loop
         if Is_Control_Character (Value (Index))
           or else Value (Index) = '/'
           or else Value (Index) = '\'
           or else Value (Index) = ':'
         then
            return False;
         end if;
      end loop;

      return Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Value, ".mp4")
        or else Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Value, ".webm")
        or else Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Value, ".mp3");
   end Is_Status_Media_Filename_Safe;

   function Is_Upload_Size_Safe
     (Size : Natural;
      Max  : Natural) return Boolean
   is
   begin
      return Size > 0 and then Size <= Max;
   end Is_Upload_Size_Safe;

   function Is_Display_Name_Safe (Value : String) return Boolean is
   begin
      return Is_Text_Safe (Value, Max_Display_Name_Length);
   end Is_Display_Name_Safe;

   function Is_Bio_Safe (Value : String) return Boolean is
   begin
      return Is_Text_Safe (Value, Max_Bio_Length, Allow_Line_Breaks => True);
   end Is_Bio_Safe;

   function Is_Metadata_Name_Safe (Value : String) return Boolean is
   begin
      return Is_Text_Safe (Value, Max_Metadata_Name);
   end Is_Metadata_Name_Safe;

   function Is_Metadata_Value_Safe (Value : String) return Boolean is
   begin
      return Is_Text_Safe
        (Value, Max_Metadata_Value, Allow_Line_Breaks => True);
   end Is_Metadata_Value_Safe;

   function Is_Metadata_Block_Safe (Value : String) return Boolean is
   begin
      return Is_Text_Safe
        (Value, Max_Metadata_Length, Allow_Line_Breaks => True);
   end Is_Metadata_Block_Safe;

   function Is_Email_Safe (Value : String) return Boolean is
   begin
      return Value = "" or else Is_Text_Safe (Value, Max_Email_Length);
   end Is_Email_Safe;

   function Is_Token_Safe (Value : String) return Boolean is
   begin
      return Value = "" or else Is_Text_Safe (Value, Max_Token_Length);
   end Is_Token_Safe;

   function Is_Language_List_Safe (Value : String) return Boolean is
   begin
      return Is_Text_Safe (Value, Max_Language_List);
   end Is_Language_List_Safe;

   function Is_Short_Setting_Safe (Value : String) return Boolean is
   begin
      return Is_Text_Safe (Value, Max_Short_Setting);
   end Is_Short_Setting_Safe;

   function Is_Natural_Number_Safe
     (Value      : String;
      Max_Length : Natural := Max_Purge_Days_Length) return Boolean
   is
   begin
      if Value = "" or else Value'Length > Max_Length then
         return False;
      end if;

      for Index in Value'Range loop
         if Value (Index) not in '0' .. '9' then
            return False;
         end if;
      end loop;

      return True;
   end Is_Natural_Number_Safe;

   function Is_Password_Safe (Value : String) return Boolean is
   begin
      return Value = "" or else Is_Text_Safe (Value, Max_Password_Length);
   end Is_Password_Safe;

   function Is_CSV_Safe (Value : String) return Boolean is
   begin
      return Is_Text_Safe (Value, Max_CSV_Length, Allow_Line_Breaks => True);
   end Is_CSV_Safe;
end Stabbypossum_Form_Helpers;
