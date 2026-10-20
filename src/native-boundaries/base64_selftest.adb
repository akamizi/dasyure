with Ada.Text_IO;
with Stabbypossum_Base64; use Stabbypossum_Base64;
with Ada.Streams;
with Stabbypossum_Byte_Strings;
procedure Base64_Selftest is
   use type Ada.Streams.Stream_Element_Offset;
   procedure Vector (Raw, Encoded : String) is
   begin
      pragma Assert (Encode (Raw) = Encoded);
      pragma Assert (Decode (Encoded) = Raw);
   end Vector;
   procedure Reject (Encoded : String) is
      Rejected : Boolean := False;
   begin
      begin
         declare
            Ignored : constant String := Decode (Encoded);
         begin
            null;
         end;
      exception
         when Invalid_Encoding => Rejected := True;
      end;
      pragma Assert (Rejected);
   end Reject;
   Bytes : String (7 .. 262);
begin
   pragma Assert (Decode_Compatible (" Z!g==" & ASCII.LF) = "f");
   pragma Assert (Decode_Compatible ("Zh==") = "f");
   pragma Assert (Decode_Compatible ("Zg") = "f");
   pragma Assert (Decode_Compatible ("-_8=") = Character'Val (251) & Character'Val (255));
   pragma Assert (Decode_Compatible ("Z") = "d");
   pragma Assert (Decode_Compatible ("!? ") = "");
   Vector ("", "");
   Vector ("f", "Zg==");
   Vector ("fo", "Zm8=");
   Vector ("foo", "Zm9v");
   Vector ("foob", "Zm9vYg==");
   Vector ("fooba", "Zm9vYmE=");
   Vector ("foobar", "Zm9vYmFy");
   Reject ("Zg");
   Reject ("Zg= ");
   Reject ("Zg==Zg==");
   Reject ("=g==");
   Reject ("====");
   Reject ("Zh==");
   Reject ("Zm9=");
   Reject ("_w==");
   Reject ("Zm9v" & ASCII.LF);
   for Index in Bytes'Range loop
      Bytes (Index) := Character'Val (Index - Bytes'First);
   end loop;
   for Size in 0 .. Bytes'Length loop
      pragma Assert
        (Decode (Encode (Bytes (Bytes'First .. Bytes'First + Size - 1))) =
           Bytes (Bytes'First .. Bytes'First + Size - 1));
      pragma Assert
        (Stabbypossum_Byte_Strings.To_String
           (Stabbypossum_Byte_Strings.To_Bytes (Bytes (Bytes'First .. Bytes'First + Size - 1))) =
           Bytes (Bytes'First .. Bytes'First + Size - 1));
   end loop;
   declare
      Raw : constant Ada.Streams.Stream_Element_Array (-2 .. 0) := (65, 0, 66);
   begin
      Vector (Stabbypossum_Byte_Strings.To_String (Raw), "QQBC");
      pragma Assert (Encode (Raw) = "QQBC");
   end;
   for A in Character loop
      for B in Character loop
         declare
            Raw : constant String := A & B;
            Encoded : constant String (11 .. 14) := Encode (Raw);
         begin
            pragma Assert (Decode (Encoded) = Raw);
            pragma Assert (Decode_Compatible (Encoded) = Raw);
         end;
      end loop;
   end loop;
   Ada.Text_IO.Put_Line ("base64 vectors, rejection and 65536 binary pairs PASS");
end Base64_Selftest;
