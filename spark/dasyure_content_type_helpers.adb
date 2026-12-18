with Dasyure_String_Helpers;
with Dasyure_URL_Helpers;

package body Dasyure_Content_Type_Helpers
  with SPARK_Mode
is

   function Contains_Literal (Value, Pattern : String) return Boolean
     with
       Global => null,
       Pre => Pattern'Length > 0
   is
   begin
      if Pattern'Length > Value'Length then
         return False;
      end if;

      for I in Value'First .. Value'Last - Pattern'Length + 1 loop
         declare
            Matches : Boolean := True;
         begin
            for J in Pattern'Range loop
               if Value (I + (J - Pattern'First)) /= Pattern (J) then
                  Matches := False;
                  exit;
               end if;
            end loop;

            if Matches then
               return True;
            end if;
         end;
      end loop;

      return False;
   end Contains_Literal;

   function Extension_From_Last_Dot (Name : String) return String is
      Dot : Natural := 0;
   begin
      for Index in reverse Name'Range loop
         if Name (Index) = '.' then
            Dot := Index;
            exit;
         end if;
      end loop;

      if Dot = 0 then
         return "";
      end if;

      return Name (Dot .. Name'Last);
   end Extension_From_Last_Dot;

   function Safe_Extension_From_Filename (Filename : String) return String is
      Base : constant String :=
        Dasyure_URL_Helpers.Last_URL_Component (Filename);
   begin
      return Extension_From_Last_Dot (Base);
   end Safe_Extension_From_Filename;

   function Attachment_Media_Type (URL : String) return String is
   begin
      return Dasyure_String_Helpers.Media_Type_By_Ext (URL);
   end Attachment_Media_Type;

   function AS2_Type_For_Media_Type (Mime : String) return String is
      use Dasyure_String_Helpers;
   begin
      if Starts_With (Mime, "image/") then
         return "Image";
      elsif Starts_With (Mime, "video/") then
         return "Video";
      elsif Starts_With (Mime, "audio/") then
         return "Audio";
      end if;

      return "Document";
   end AS2_Type_For_Media_Type;

   function UI_Static_Content_Type (Path : String) return String is
   begin
      if Contains_Literal (Path, ".css") then
         return "text/css";
      elsif Contains_Literal (Path, ".webmanifest") then
         return "application/manifest+json";
      elsif Contains_Literal (Path, ".js") then
         return "application/javascript";
      elsif Contains_Literal (Path, ".woff2") then
         return "font/woff2";
      elsif Contains_Literal (Path, ".woff") then
         return "font/woff";
      elsif Contains_Literal (Path, ".ttf") then
         return "font/ttf";
      elsif Contains_Literal (Path, ".otf") then
         return "font/otf";
      elsif Contains_Literal (Path, ".eot") then
         return "application/vnd.ms-fontobject";
      elsif Contains_Literal (Path, ".svg") then
         return "image/svg+xml";
      elsif Contains_Literal (Path, ".png") then
         return "image/png";
      elsif Contains_Literal (Path, ".jpg")
        or else Contains_Literal (Path, ".jpeg")
      then
         return "image/jpeg";
      end if;

      return "application/octet-stream";
   end UI_Static_Content_Type;

end Dasyure_Content_Type_Helpers;
