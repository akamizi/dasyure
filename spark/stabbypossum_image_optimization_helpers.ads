package Stabbypossum_Image_Optimization_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Output_Bytes : constant Natural := 512 * 1_024;
   Max_Image_Pixels : constant Natural := 33_177_600;
   Resize_Percent   : constant Positive := 85;
   Max_Resize_Passes : constant Natural := 32;

   type Image_Kind is
     (Unsupported_Image, JPEG_Image, PNG_Image, WebP_Image, GIF_Image);

   type Optimization_Decision is
     (Reject_Image, Accept_Image, Resize_Again, Preserve_Animated_GIF);

   function Kind_From_Filename (Filename : String) return Image_Kind
     with Global => null;

   function Magic_Matches
     (Kind   : Image_Kind;
      Prefix : String) return Boolean
     with Global => null;

   function Decoder_Format_Matches
     (Kind   : Image_Kind;
      Format : String) return Boolean
     with Global => null;

   function Compression_Quality
     (Kind : Image_Kind;
      Pass : Natural) return Positive
     with
       Global => null,
       Post => Compression_Quality'Result in 35 .. 90;

   function Dimensions_Allowed
     (Width, Height : Natural) return Boolean
     with Global => null;

   function Decide
     (Kind           : Image_Kind;
      Format_Matched : Boolean;
      Frame_Count    : Natural;
      Output_Bytes   : Natural;
      Resize_Passes  : Natural) return Optimization_Decision
     with Global => null;
end Stabbypossum_Image_Optimization_Helpers;
