with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Unicode.CES.Utf8;
with Unicode.CES.Utf16;
with Unicode.CES.Utf32;
with Stabbypossum_Byte_Strings;
package body Native_HTTP_XML is
   procedure Free is new Ada.Unchecked_Deallocation (Buffer_State, State_Access);
   overriding procedure Finalize (Item : in out Owner) is
   begin
      Free (Item.State);
   end Finalize;
   procedure Fill (From : HTTP_Input; Minimum : Positive) is
      use Ada.Streams;
      State : Buffer_State renames From.Buffer.State.all;
      Remaining : constant Natural := State.Last - State.First + 1;
   begin
      if Remaining >= Minimum or else State.Finished then return; end if;
      State.Bytes (1 .. Remaining) := State.Bytes (State.First .. State.Last);
      State.First := 1;
      State.Last := Remaining;
      while State.Last < Minimum and then not State.Finished loop
         declare
            Chunk : Stream_Element_Array (1 .. Stream_Element_Offset (State.Bytes'Length - State.Last));
            Last : Stream_Element_Offset;
         begin
            Native_HTTP_Client.Read_Some (From.Reader.all, Chunk, Last);
            if Last < Chunk'First then
               State.Finished := True;
            else
               State.Bytes (State.Last + 1 .. State.Last + Natural (Last)) :=
                 Stabbypossum_Byte_Strings.To_String (Chunk (1 .. Last));
               State.Last := State.Last + Natural (Last);
            end if;
         end;
      end loop;
   end Fill;
   procedure Initialize (Input : in out HTTP_Input) is
      use Unicode.CES;
      Size : Natural;
      BOM : Bom_Type;
   begin
      Fill (Input, 4);
      Read_Bom (Input.Buffer.State.Bytes (1 .. Input.Buffer.State.Last), Size, BOM);
      case BOM is
         when Utf16_LE => Input.Set_Encoding (Utf16.Utf16_LE_Encoding);
         when Utf16_BE => Input.Set_Encoding (Utf16.Utf16_BE_Encoding);
         when Utf32_LE => Input.Set_Encoding (Utf32.Utf32_LE_Encoding);
         when Utf32_BE => Input.Set_Encoding (Utf32.Utf32_BE_Encoding);
         when Utf8_All | Unknown => Input.Set_Encoding (Utf8.Utf8_Encoding);
         when others => raise Invalid_Encoding;
      end case;
      Input.Buffer.State.First := Size + 1;
   end Initialize;
   overriding function Eof (From : HTTP_Input) return Boolean is
   begin
      Fill (From, 1);
      return From.Buffer.State.First > From.Buffer.State.Last;
   end Eof;
   overriding procedure Next_Char (From : in out HTTP_Input; C : out Unicode.Unicode_Char) is
      State : Buffer_State renames From.Buffer.State.all;
   begin
      Fill (From, 6);
      if State.First > State.Last then raise Unicode.CES.Invalid_Encoding; end if;
      From.Get_Encoding.Read (State.Bytes (1 .. State.Last), State.First, C);
      C := From.Get_Character_Set.To_Unicode (C);
   end Next_Char;
end Native_HTTP_XML;
