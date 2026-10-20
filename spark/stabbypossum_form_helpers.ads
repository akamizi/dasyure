package Stabbypossum_Form_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Display_Name_Length : constant Natural := 64;
   Max_Bio_Length          : constant Natural := 5000;
   Max_Metadata_Length     : constant Natural := 8192;
   Max_Metadata_Name       : constant Natural := 64;
   Max_Metadata_Value      : constant Natural := 2048;
   Max_URL_Length          : constant Natural := 2048;
   Max_Email_Length        : constant Natural := 320;
   Max_Token_Length        : constant Natural := 4096;
   Max_Language_List       : constant Natural := 512;
   Max_Short_Setting       : constant Natural := 128;
   Max_Password_Length     : constant Natural := 1024;
   Max_CSV_Length          : constant Natural := 1_048_576;
   Max_Purge_Days_Length   : constant Natural := 5;
   Max_Profile_Image_Bytes : constant Natural := 1_048_576;
   Max_Media_Bytes         : constant Natural := 16_777_216;

   function Is_Control_Character (Ch : Character) return Boolean
     with Global => null;

   function Is_Text_Safe
     (Value             : String;
      Max_Length        : Natural;
      Allow_Line_Breaks : Boolean := False) return Boolean
     with Global => null;

   function Is_Profile_URL_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Image_Filename_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Status_Media_Filename_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Upload_Size_Safe
     (Size : Natural;
      Max  : Natural) return Boolean
     with Global => null;

   function Is_Display_Name_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Bio_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Metadata_Name_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Metadata_Value_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Metadata_Block_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Email_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Token_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Language_List_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Short_Setting_Safe (Value : String) return Boolean
     with Global => null;

   function Is_Natural_Number_Safe
     (Value      : String;
      Max_Length : Natural := Max_Purge_Days_Length) return Boolean
     with Global => null;

   function Is_Password_Safe (Value : String) return Boolean
     with Global => null;

   function Is_CSV_Safe (Value : String) return Boolean
     with Global => null;
end Stabbypossum_Form_Helpers;
