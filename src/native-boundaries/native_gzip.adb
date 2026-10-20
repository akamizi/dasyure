with Interfaces.C;
with System;
package body Native_GZip is
   package C renames Interfaces.C;
   use type C.int;
   use type System.Address;
   function Compress
     (Data : System.Address; Length : C.size_t;
      Output : out System.Address; Size : out C.size_t) return C.int
     with Import, Convention => C, External_Name => "xeno_gzip_compress";
   procedure Release (Data : System.Address)
     with Import, Convention => C, External_Name => "xeno_gzip_free";
   function Compress_Max (Data : Ada.Streams.Stream_Element_Array)
     return Ada.Strings.Unbounded.Unbounded_String
   is
      Output : System.Address := System.Null_Address;
      Size : C.size_t := 0;
   begin
      if Compress (Data'Address, Data'Length, Output, Size) /= 0 then
         raise Constraint_Error with "gzip compression failed";
      end if;
      declare
         Bytes : String (1 .. Natural (Size)) with Import, Address => Output;
         Result : constant Ada.Strings.Unbounded.Unbounded_String :=
           Ada.Strings.Unbounded.To_Unbounded_String (Bytes);
      begin
         Release (Output);
         Output := System.Null_Address;
         return Result;
      end;
   exception
      when others =>
         if Output /= System.Null_Address then Release (Output); end if;
         raise;
   end Compress_Max;
end Native_GZip;
