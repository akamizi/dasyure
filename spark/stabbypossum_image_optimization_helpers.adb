with Stabbypossum_String_Helpers;

package body Stabbypossum_Image_Optimization_Helpers
  with SPARK_Mode
is
   function Kind_From_Filename (Filename : String) return Image_Kind is
   begin
      if Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Filename, ".jpg")
        or else Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Filename, ".jpeg")
      then
         return JPEG_Image;
      elsif Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Filename, ".png")
      then
         return PNG_Image;
      elsif Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Filename, ".webp")
      then
         return WebP_Image;
      elsif Stabbypossum_String_Helpers.Ends_With_ASCII_Case_Insensitive
          (Filename, ".gif")
      then
         return GIF_Image;
      else
         return Unsupported_Image;
      end if;
   end Kind_From_Filename;

   function Magic_Matches
     (Kind   : Image_Kind;
      Prefix : String) return Boolean
   is
   begin
      case Kind is
         when JPEG_Image =>
            return Prefix'Length >= 3
              and then Character'Pos (Prefix (Prefix'First)) = 16#FF#
              and then Character'Pos (Prefix (Prefix'First + 1)) = 16#D8#
              and then Character'Pos (Prefix (Prefix'First + 2)) = 16#FF#;
         when PNG_Image =>
            return Prefix'Length >= 8
              and then Prefix (Prefix'First .. Prefix'First + 7) =
                Character'Val (16#89#) & "PNG" & ASCII.CR & ASCII.LF
                & Character'Val (16#1A#) & ASCII.LF;
         when WebP_Image =>
            return Prefix'Length >= 12
              and then Prefix (Prefix'First .. Prefix'First + 3) = "RIFF"
              and then Prefix (Prefix'First + 8 .. Prefix'First + 11) =
                "WEBP";
         when GIF_Image =>
            return Prefix'Length >= 6
              and then
                (Prefix (Prefix'First .. Prefix'First + 5) = "GIF87a"
                 or else
                   Prefix (Prefix'First .. Prefix'First + 5) = "GIF89a");
         when Unsupported_Image =>
            return False;
      end case;
   end Magic_Matches;

   function Decoder_Format_Matches
     (Kind   : Image_Kind;
      Format : String) return Boolean
   is
   begin
      case Kind is
         when JPEG_Image =>
            return Format = "JPEG" or else Format = "JPG";
         when PNG_Image =>
            return Format = "PNG";
         when WebP_Image =>
            return Format = "WEBP";
         when GIF_Image =>
            return Format = "GIF";
         when Unsupported_Image =>
            return False;
      end case;
   end Decoder_Format_Matches;

   function Compression_Quality
     (Kind : Image_Kind;
      Pass : Natural) return Positive
   is
      pragma Unreferenced (Kind);
   begin
      if Pass >= 10 then
         return 35;
      else
         return 85 - 5 * Pass;
      end if;
   end Compression_Quality;

   function Dimensions_Allowed
     (Width, Height : Natural) return Boolean
   is
   begin
      return Width > 0
        and then Height > 0
        and then Width <= Max_Image_Pixels / Height;
   end Dimensions_Allowed;

   function Decide
     (Kind           : Image_Kind;
      Format_Matched : Boolean;
      Frame_Count    : Natural;
      Output_Bytes   : Natural;
      Resize_Passes  : Natural) return Optimization_Decision
   is
   begin
      if Kind = Unsupported_Image
        or else not Format_Matched
        or else Frame_Count = 0
      then
         return Reject_Image;
      elsif Kind = GIF_Image and then Frame_Count > 1 then
         return Preserve_Animated_GIF;
      elsif Output_Bytes > 0 and then Output_Bytes <= Max_Output_Bytes then
         return Accept_Image;
      elsif Resize_Passes >= Max_Resize_Passes then
         return Reject_Image;
      else
         return Resize_Again;
      end if;
   end Decide;
end Stabbypossum_Image_Optimization_Helpers;
