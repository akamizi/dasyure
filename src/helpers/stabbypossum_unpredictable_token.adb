with Ada.Streams;
with Ada.Streams.Stream_IO;

with Stabbypossum_Number_Format_Helpers;

package body Stabbypossum_Unpredictable_Token is

   Urandom_Path : constant String := "/dev/urandom";

   --  GNAT.Stream_IO.Open is not safe to enter concurrently from multiple
   --  AWS request tasks.  Keep the kernel entropy read behind this tiny
   --  helper-local gate; callers still receive independent bytes and no
   --  filesystem/spool lock is involved.
   protected Entropy_Gate is
      entry Acquire;
      procedure Release;
   private
      Busy : Boolean := False;
   end Entropy_Gate;

   protected body Entropy_Gate is
      entry Acquire when not Busy is
      begin
         Busy := True;
      end Acquire;

      procedure Release is
      begin
         Busy := False;
      end Release;
   end Entropy_Gate;

   function Random_Bytes (Count : Positive) return String is
      use Ada.Streams;
      Buffer : Stream_Element_Array (1 .. Stream_Element_Offset (Count));
      Last   : Stream_Element_Offset;
      File   : Stream_IO.File_Type;
      Result : String (1 .. Count);
      Locked : Boolean := False;
   begin
      Entropy_Gate.Acquire;
      Locked := True;
      Stream_IO.Open (File, Stream_IO.In_File, Urandom_Path);
      Stream_IO.Read (File, Buffer, Last);
      Stream_IO.Close (File);
      Entropy_Gate.Release;
      Locked := False;

      if Last /= Buffer'Last then
         raise Program_Error with
           "stabbypossum_unpredictable_token: short read from " & Urandom_Path;
      end if;

      for Index in Buffer'Range loop
         Result (Positive (Index)) := Character'Val (Natural (Buffer (Index)));
      end loop;

      return Result;
   exception
      when others =>
         if Stream_IO.Is_Open (File) then
            begin
               Stream_IO.Close (File);
            exception
               when others =>
                  null;
            end;
         end if;
         if Locked then
            Entropy_Gate.Release;
         end if;
         raise;
   end Random_Bytes;

   function Random_Hex (Length : Positive) return String is
      Byte_Count : constant Positive := (Length + 1) / 2;
      Hex_Full   : constant String :=
        Stabbypossum_Number_Format_Helpers.Hex_Encode (Random_Bytes (Byte_Count));
   begin
      return Hex_Full (Hex_Full'First .. Hex_Full'First + Length - 1);
   end Random_Hex;

end Stabbypossum_Unpredictable_Token;
