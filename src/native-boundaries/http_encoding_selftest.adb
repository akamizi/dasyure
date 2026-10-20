with Ada.Text_IO;
with Stabbypossum_Compression_Helpers;
with Stabbypossum_String_Helpers;
procedure HTTP_Encoding_Selftest is
   function Accepts (Value : String) return Boolean
     renames Stabbypossum_Compression_Helpers.Accepts_GZip;
   Offset : constant String (9 .. 12) := "gzip";
begin
   pragma Assert (Accepts ("gzip"));
   pragma Assert (Accepts (Offset));
   pragma Assert (Accepts ("br, GZip;q=0.5"));
   pragma Assert (Accepts ("*;q=1"));
   pragma Assert (Accepts (" gzip ; q=0.001 "));
   pragma Assert (Accepts ("gzip;q=1.000"));
   pragma Assert (not Accepts (""));
   pragma Assert (not Accepts ("br"));
   pragma Assert (not Accepts ("gzip;q=0,*;q=1"));
   pragma Assert (not Accepts ("*;q=0,gzip;q=0"));
   pragma Assert (not Accepts ("gzip;q=1.001"));
   pragma Assert (not Accepts ("gzip;q=-1"));
   pragma Assert (not Accepts ("gzip;q=0.0001"));
   pragma Assert (not Accepts ("gzip;foo=bar"));
   pragma Assert (not Accepts ("gzip;q=0;q=1"));
   pragma Assert (not Accepts (", ,"));
   pragma Assert (Stabbypossum_String_Helpers.Trim_OWS (" " & ASCII.HT) = "");
   Ada.Text_IO.Put_Line ("HTTP encoding negotiation PASS");
end HTTP_Encoding_Selftest;
