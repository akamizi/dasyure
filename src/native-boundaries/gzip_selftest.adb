with Ada.Command_Line;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Native_GZip;
with Stabbypossum_Byte_Strings;
with Stabbypossum_FS;
procedure GZip_Selftest is
   Root : constant String := Ada.Command_Line.Argument (1);
   Data : String (1 .. 65_536);
begin
   for I in Data'Range loop Data (I) := Character'Val ((I - 1) mod 256); end loop;
   declare
      Compressed : constant String := Ada.Strings.Unbounded.To_String
        (Native_GZip.Compress_Max (Stabbypossum_Byte_Strings.To_Bytes (Data)));
      Empty : constant String := Ada.Strings.Unbounded.To_String
        (Native_GZip.Compress_Max (Stabbypossum_Byte_Strings.To_Bytes ("")));
   begin
      pragma Assert (Compressed'Length < Data'Length);
      pragma Assert (Compressed (1 .. 2) = Character'Val (31) & Character'Val (139));
      pragma Assert (Stabbypossum_FS.Write_Raw_File_Under (Root, Root & "/input", Data));
      pragma Assert (Stabbypossum_FS.Write_Raw_File_Under (Root, Root & "/output.gz", Compressed));
      pragma Assert (Stabbypossum_FS.Write_Raw_File_Under (Root, Root & "/empty.gz", Empty));
   end;
   Ada.Text_IO.Put_Line ("native gzip corpus ready");
end GZip_Selftest;
