with Stabbypossum_HTTP_Helpers;
with Stabbypossum_String_Helpers;

package body Stabbypossum_Remote_Emoji_Helpers
  with SPARK_Mode
is
   function Remote_Emoji_Accepted
     (Result : Remote_Emoji_Check_Result) return Boolean is
   begin
      return Result.Status = Remote_Emoji_OK;
   end Remote_Emoji_Accepted;

   function Is_Remote_Emoji_Shortcode_Character
     (Ch : Character) return Boolean is
   begin
      return Ch in 'A' .. 'Z'
        or else Ch in 'a' .. 'z'
        or else Ch in '0' .. '9'
        or else Ch = '_';
   end Is_Remote_Emoji_Shortcode_Character;

   function Is_Remote_Emoji_Shortcode
     (Value : String) return Boolean
   is
   begin
      if Value'Length = 0
        or else Value'Length > Max_Remote_Emoji_Shortcode_Length
      then
         return False;
      end if;

      for Index in Value'Range loop
         if not Is_Remote_Emoji_Shortcode_Character (Value (Index)) then
            return False;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index =>
              Is_Remote_Emoji_Shortcode_Character (Value (Seen)));
      end loop;

      return True;
   end Is_Remote_Emoji_Shortcode;

   function Is_Remote_Emoji_Tag_Name
     (Value : String) return Boolean
   is
   begin
      if Value'Length < 3
        or else Value'Length > Max_Remote_Emoji_Shortcode_Length + 2
      then
         return False;
      end if;

      if Value (Value'First) /= ':' or else Value (Value'Last) /= ':' then
         return False;
      end if;

      return Is_Remote_Emoji_Shortcode
        (Value (Value'First + 1 .. Value'Last - 1));
   end Is_Remote_Emoji_Tag_Name;

   function Is_Remote_Emoji_URL_Safe
     (URL : String) return Boolean
   is
   begin
      return URL'Length <= Max_Remote_Emoji_URL_Length
        and then Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (URL);
   end Is_Remote_Emoji_URL_Safe;

   function Is_Remote_Emoji_Content_Type
     (Content_Type : String) return Boolean
   is
   begin
      return Content_Type'Length <= Max_Remote_Emoji_Content_Type_Length
        and then
          (Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Content_Type, "image/gif")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Content_Type, "image/png")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Content_Type, "image/jpeg")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Content_Type, "image/webp")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Content_Type, "image/avif"));
   end Is_Remote_Emoji_Content_Type;

   function Is_Remote_Emoji_URL_Extension
     (URL : String) return Boolean
   is
      Media_Type : constant String :=
        Stabbypossum_String_Helpers.Media_Type_By_Ext (URL);
   begin
      return Media_Type = "image/gif"
        or else Media_Type = "image/png"
        or else Media_Type = "image/jpeg"
        or else Media_Type = "image/webp"
        or else Media_Type = "image/avif";
   end Is_Remote_Emoji_URL_Extension;

   function Remote_Emoji_Cache_Extension
     (Content_Type : String) return String
   is
   begin
      if Stabbypossum_HTTP_Helpers.Content_Type_Matches
        (Content_Type, "image/gif")
      then
         return ".gif";
      elsif Stabbypossum_HTTP_Helpers.Content_Type_Matches
        (Content_Type, "image/png")
      then
         return ".png";
      elsif Stabbypossum_HTTP_Helpers.Content_Type_Matches
        (Content_Type, "image/jpeg")
      then
         return ".jpg";
      elsif Stabbypossum_HTTP_Helpers.Content_Type_Matches
        (Content_Type, "image/webp")
      then
         return ".webp";
      else
         return ".avif";
      end if;
   end Remote_Emoji_Cache_Extension;

   function Is_Remote_Emoji_Cache_Name
     (Name : String) return Boolean
   is
      Prefix : constant String := "remote-emoji-";
      Dot    : Natural := 0;
   begin
      if Name'Length < Prefix'Length + 32 + 4 then
         return False;
      end if;

      if Name (Name'First .. Name'First + Prefix'Length - 1) /= Prefix then
         return False;
      end if;

      for Index in Name'First + Prefix'Length .. Name'Last loop
         if Name (Index) = '.' then
            Dot := Index;
            exit;
         end if;

         if not (Name (Index) in '0' .. '9'
                 or else Name (Index) in 'a' .. 'f'
                 or else Name (Index) in 'A' .. 'F')
         then
            return False;
         end if;

         pragma Loop_Invariant
           (Dot = 0
            and then
              (for all Seen in Name'First + Prefix'Length .. Index =>
                 Name (Seen) in '0' .. '9'
                 or else Name (Seen) in 'a' .. 'f'
                 or else Name (Seen) in 'A' .. 'F'));
      end loop;

      if Dot /= Name'First + Prefix'Length + 32 then
         return False;
      end if;

      declare
         Ext : constant String := Name (Dot .. Name'Last);
      begin
         return Ext = ".gif"
           or else Ext = ".png"
           or else Ext = ".jpg"
           or else Ext = ".webp"
           or else Ext = ".avif";
      end;
   end Is_Remote_Emoji_Cache_Name;

   function Check_Remote_Emoji
     (Name         : String;
      URL          : String;
      Content_Type : String;
      Body_Length  : Natural) return Remote_Emoji_Check_Result
   is
   begin
      if not Is_Remote_Emoji_Tag_Name (Name) then
         return (Status => Remote_Emoji_Bad_Name);
      end if;

      if not Is_Remote_Emoji_URL_Safe (URL) then
         return (Status => Remote_Emoji_Bad_URL);
      end if;

      if not Is_Remote_Emoji_Content_Type (Content_Type) then
         return (Status => Remote_Emoji_Bad_Content_Type);
      end if;

      if Body_Length = 0 then
         return (Status => Remote_Emoji_Empty_Body);
      end if;

      if Body_Length > Max_Remote_Emoji_Bytes then
         return (Status => Remote_Emoji_Too_Large);
      end if;

      return (Status => Remote_Emoji_OK);
   end Check_Remote_Emoji;
end Stabbypossum_Remote_Emoji_Helpers;
