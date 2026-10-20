with Interfaces;
with System.Address_To_Access_Conversions;
with Stabbypossum_FS;
with Stabbypossum_Log;
with Stabbypossum_Unpredictable_Token;
with Stabbypossum_HTTP_In_Helpers;
package body Native_HTTP_Uploads is
   use Ada.Strings.Unbounded;
   package C renames Interfaces.C;
   package CS renames Interfaces.C.Strings;
   use type C.int;
   use type C.size_t;
   use type Interfaces.Unsigned_64;
   package Pointers is new System.Address_To_Access_Conversions (Session);
   type Part_Callback is access function
     (Context : System.Address; Name, Filename, Media_Type, Bytes : CS.chars_ptr;
      Offset : Interfaces.Unsigned_64; Size : C.size_t) return C.int with Convention => C;
   function Parse_Form (Connection : System.Address; Body_Address : CS.chars_ptr; Size : C.size_t;
                        Visit : Part_Callback; Context : System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_mhd_parse_form";
   procedure Copy_Bytes (Source : CS.chars_ptr; Destination : System.Address; Offset, Size : C.size_t)
     with Import, Convention => C, External_Name => "xeno_mhd_copy_slice";
   procedure Finish_Part (Owner : in out Session) is
   begin
      if not Owner.Have_Part or else Owner.Failed then return; end if;
      if Length (Owner.Filename) = 0 then
         Stabbypossum_HTTP_Parameters.Add (Owner.Form, To_String (Owner.Name), To_String (Owner.Bytes));
      else
         declare
            Path : constant String := To_String (Owner.Root) & "/upload-" &
              Stabbypossum_Unpredictable_Token.Random_Hex (32);
         begin
            if not Stabbypossum_FS.Write_Secret_File_Under
              (To_String (Owner.Root), Path, To_String (Owner.Bytes), Overwrite => False)
            then
               Owner.Failed := True;
            else
               begin
                  Stabbypossum_HTTP_Attachments.Add (Owner.Files, To_String (Owner.Name),
                    To_String (Owner.Filename), To_String (Owner.Media_Type), Path);
               exception
                  when others =>
                     declare
                        Removed : constant Boolean
                          := Stabbypossum_FS.Delete_File_Under (To_String (Owner.Root),
                          Path);
                     begin
                        if not Removed then Stabbypossum_Log.Error ("http.upload cleanup failed path="
                          & Path);
                          end if;
                     end;
                     raise;
               end;
            end if;
         end;
      end if;
      Owner.Bytes := Null_Unbounded_String;
      Owner.Have_Part := False;
   end Finish_Part;
   function Part
     (Context : System.Address; Name, Filename, Media_Type, Bytes : CS.chars_ptr;
      Offset : Interfaces.Unsigned_64; Size : C.size_t) return C.int with Convention => C;
   function Part
     (Context : System.Address; Name, Filename, Media_Type, Bytes : CS.chars_ptr;
      Offset : Interfaces.Unsigned_64; Size : C.size_t) return C.int
   is
      Owner : constant Pointers.Object_Pointer := Pointers.To_Pointer (Context);
   begin
      if Owner.Failed then return 0; end if;
      if Offset = 0 then
         Finish_Part (Owner.all);
         if Owner.Failed or else Owner.Parts >= 256 then Owner.Failed := True; return 0; end if;
         Owner.Parts := Owner.Parts + 1;
         Owner.Name := To_Unbounded_String (CS.Value (Name));
         Owner.Filename := To_Unbounded_String (CS.Value (Filename));
         Owner.Media_Type := To_Unbounded_String (CS.Value (Media_Type));
         Owner.Have_Part := True;
      end if;
      if not Owner.Have_Part or else Offset /= Interfaces.Unsigned_64 (Length (Owner.Bytes))
        or else Size > C.size_t (Stabbypossum_HTTP_In_Helpers.Max_Multipart_Length - Length (Owner.Bytes))
      then Owner.Failed := True; return 0; end if;
      if Size > 0 then
         declare
            Buffer : String (1 .. 4096);
            Cursor : C.size_t := 0;
         begin
            while Cursor < Size loop
               declare
                  Count : constant C.size_t := C.size_t'Min (Buffer'Length, Size - Cursor);
               begin
                  Copy_Bytes (Bytes, Buffer'Address, Cursor, Count);
                  Append (Owner.Bytes, Buffer (1 .. Natural (Count)));
                  Cursor := Cursor + Count;
               end;
            end loop;
         end;
      end if;
      return 1;
   exception
      when others => Owner.Failed := True; return 0;
   end Part;
   procedure Parse
     (Owner : in out Session; Request : in out Stabbypossum_HTTP_Request.Data;
      Connection : System.Address; Body_Address : CS.chars_ptr; Size : C.size_t;
      Root : String; Success : out Boolean)
   is
   begin
      Success := False;
      Owner.Root := To_Unbounded_String (Root);
      Owner.Form := Stabbypossum_HTTP_Request.Parameters (Request);
      if Root = "" then return; end if;
      if Parse_Form (Connection, Body_Address, Size, Part'Access, Owner'Address) = 0 then return; end if;
      Finish_Part (Owner);
      if Owner.Failed then return; end if;
      Stabbypossum_HTTP_Request.Set_Uploads (Request, Owner.Files, Owner.Form);
      Success := True;
   exception
      when others => Success := False;
   end Parse;
   overriding procedure Finalize (Owner : in out Session) is
   begin
      for Index in 1 .. Stabbypossum_HTTP_Attachments.Count (Owner.Files) loop
         declare
            Path : constant String := Stabbypossum_HTTP_Attachments.Local_Filename
              (Stabbypossum_HTTP_Attachments.Get (Owner.Files, Index));
         begin
            if not Stabbypossum_FS.Delete_File_Under (To_String (Owner.Root), Path) then
               Stabbypossum_Log.Error ("http.upload cleanup failed path=" & Path & " operation=delete");
            end if;
         exception
            when others => Stabbypossum_Log.Error ("http.upload cleanup exception path=" & Path);
         end;
      end loop;
   end Finalize;
end Native_HTTP_Uploads;
