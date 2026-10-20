with Ada.Strings.Unbounded;
with Interfaces.C;
with Interfaces.C.Strings;
with System;

with GNAT.SHA1;

with Stabbypossum_Password_Hash_Helpers;
with Stabbypossum_Unpredictable_Token;

package body Stabbypossum_Password_Hash is

   use Ada.Strings.Unbounded;
   use type Interfaces.C.int;

   Digest_Bytes    : constant := 32;
   Salt_Hex_Length : constant := 32;

   type Byte_Array is array (Positive range <>) of Interfaces.C.unsigned_char;

   function C_Scrypt
     (Password        : Interfaces.C.Strings.chars_ptr;
      Password_Length : Interfaces.C.size_t;
      Salt            : System.Address;
      Salt_Length     : Interfaces.C.size_t;
      Cost            : Interfaces.C.unsigned_long_long;
      Block           : Interfaces.C.unsigned_long_long;
      Parallel        : Interfaces.C.unsigned_long_long;
      Output          : System.Address;
      Output_Length   : Interfaces.C.size_t) return Interfaces.C.int
     with Import => True, Convention => C,
          External_Name => "stabbypossum_scrypt_hash";

   function Trimmed (Value : Natural) return String is
      Text : constant String := Natural'Image (Value);
   begin
      return Text (Text'First + 1 .. Text'Last);
   end Trimmed;

   function Starts_With_Prefix (Value : String) return Boolean is
   begin
      return Value'Length > Scrypt_Prefix'Length
        and then Value (Value'First .. Value'First + Scrypt_Prefix'Length - 1)
          = Scrypt_Prefix;
   end Starts_With_Prefix;

   function Hex_Of (Value : Byte_Array) return String is
      Digits_Text : constant String := "0123456789abcdef";
      Result      : String (1 .. Value'Length * 2) := [others => '0'];
      Position    : Natural := 0;
   begin
      for Item of Value loop
         Position := Position + 1;
         Result (Position * 2 - 1) := Digits_Text (Natural (Item) / 16 + 1);
         Result (Position * 2) := Digits_Text (Natural (Item) mod 16 + 1);
      end loop;

      return Result;
   end Hex_Of;

   function Hex_Value (Ch : Character) return Natural is
   begin
      case Ch is
         when '0' .. '9' => return Character'Pos (Ch) - Character'Pos ('0');
         when 'a' .. 'f' =>
            return Character'Pos (Ch) - Character'Pos ('a') + 10;
         when 'A' .. 'F' =>
            return Character'Pos (Ch) - Character'Pos ('A') + 10;
         when others => return 0;
      end case;
   end Hex_Value;

   function Bytes_Of (Hex : String) return Byte_Array is
      Result : Byte_Array (1 .. Hex'Length / 2) := [others => 0];
   begin
      for Index in Result'Range loop
         Result (Index) :=
           Interfaces.C.unsigned_char
             (Hex_Value (Hex (Hex'First + (Index - 1) * 2)) * 16
              + Hex_Value (Hex (Hex'First + (Index - 1) * 2 + 1)));
      end loop;

      return Result;
   end Bytes_Of;

   --  The uid goes into the derivation alongside the salt, so the same
   --  password held by two accounts hashes differently even if a salt
   --  were ever repeated.
   procedure Derive
     (UID      : String;
      Password : String;
      Salt_Hex : String;
      Cost     : Natural;
      Block    : Natural;
      Parallel : Natural;
      Digest   : in out Byte_Array;
      Success  : out Boolean)
   is
      Material : constant String := UID & ":" & Password;
      Salt     : Byte_Array := Bytes_Of (Salt_Hex);
      Text     : Interfaces.C.Strings.chars_ptr :=
        Interfaces.C.Strings.New_String (Material);
   begin
      if Salt'Length = 0 or else Digest'Length = 0 then
         Interfaces.C.Strings.Free (Text);
         Success := False;
         return;
      end if;

      Success :=
        C_Scrypt
          (Text, Interfaces.C.size_t (Material'Length),
           Salt (Salt'First)'Address, Interfaces.C.size_t (Salt'Length),
           Interfaces.C.unsigned_long_long (Cost),
           Interfaces.C.unsigned_long_long (Block),
           Interfaces.C.unsigned_long_long (Parallel),
           Digest (Digest'First)'Address,
           Interfaces.C.size_t (Digest'Length)) = 1;
      Interfaces.C.Strings.Free (Text);
   exception
      when others =>
         Interfaces.C.Strings.Free (Text);
         Success := False;
   end Derive;

   --  The old form: "<nonce>:<sha1 hex>", one pass over nonce, uid and
   --  password.  Kept only so an existing basedir still logs in.
   function Legacy_Matches
     (UID      : String;
      Password : String;
      Stored   : String) return Boolean
   is
      Colon : Natural := 0;
   begin
      for Index in Stored'Range loop
         if Stored (Index) = ':' then
            Colon := Index;
            exit;
         end if;
      end loop;

      if Colon = 0 or else Colon = Stored'First or else Colon = Stored'Last
      then
         return False;
      end if;

      declare
         Nonce : constant String := Stored (Stored'First .. Colon - 1);
      begin
         if Nonce'Length > Stabbypossum_Password_Hash_Helpers.Max_Part_Length
           or else UID'Length
             > Stabbypossum_Password_Hash_Helpers.Max_Part_Length
           or else Password'Length
             > Stabbypossum_Password_Hash_Helpers.Max_Part_Length
         then
            return False;
         end if;

         declare
            Rebuilt : constant String :=
              Stabbypossum_Password_Hash_Helpers.Formatted
                (Nonce,
                 GNAT.SHA1.Digest
                   (Stabbypossum_Password_Hash_Helpers.Combined
                      (Nonce, UID, Password)));
         begin
            if Rebuilt'Length
              > Stabbypossum_Password_Hash_Helpers.Max_Part_Length
              or else Stored'Length
                > Stabbypossum_Password_Hash_Helpers.Max_Part_Length
            then
               return False;
            end if;

            return Stabbypossum_Password_Hash_Helpers.Constant_Time_Equal
              (Stored, Rebuilt);
         end;
      end;
   end Legacy_Matches;

   --  "scrypt$N$r$p$salt$digest" taken apart.  Anything that does not
   --  have exactly those five fields is refused rather than guessed at.
   function Split_Scrypt
     (Stored     : String;
      Cost       : out Natural;
      Block      : out Natural;
      Parallel   : out Natural;
      Salt_Hex   : out Unbounded_String;
      Digest_Hex : out Unbounded_String) return Boolean
   is
      Field : array (1 .. 5) of Unbounded_String :=
        [others => Null_Unbounded_String];
      Index : Positive := 1;
      Start : Positive := Stored'First + Scrypt_Prefix'Length;
   begin
      Cost := 0;
      Block := 0;
      Parallel := 0;
      Salt_Hex := Null_Unbounded_String;
      Digest_Hex := Null_Unbounded_String;

      for Position in Start .. Stored'Last loop
         if Stored (Position) = '$' then
            if Position > Start then
               Field (Index) :=
                 To_Unbounded_String (Stored (Start .. Position - 1));
            end if;

            if Index = Field'Last then
               return False;
            end if;

            Index := Index + 1;
            Start := Position + 1;
         end if;
      end loop;

      if Index /= Field'Last or else Start > Stored'Last then
         return False;
      end if;

      Field (Index) := To_Unbounded_String (Stored (Start .. Stored'Last));

      for Item of Field loop
         if Length (Item) = 0 then
            return False;
         end if;
      end loop;

      Cost := Natural'Value (To_String (Field (1)));
      Block := Natural'Value (To_String (Field (2)));
      Parallel := Natural'Value (To_String (Field (3)));
      Salt_Hex := Field (4);
      Digest_Hex := Field (5);

      return Cost > 0 and then Block > 0 and then Parallel > 0
        and then Length (Salt_Hex) mod 2 = 0
        and then Length (Digest_Hex) mod 2 = 0
        and then Length (Digest_Hex) >= 32;
   exception
      when others =>
         return False;
   end Split_Scrypt;

   function Hash_New (UID : String; Password : String) return String is
      Salt_Hex : constant String :=
        Stabbypossum_Unpredictable_Token.Random_Hex (Salt_Hex_Length);
      Digest   : Byte_Array (1 .. Digest_Bytes) := [others => 0];
      Success  : Boolean;
   begin
      Derive (UID, Password, Salt_Hex,
              Default_Cost, Default_Block, Default_Parallel,
              Digest, Success);

      if not Success then
         return "";
      end if;

      return Scrypt_Prefix
        & Trimmed (Default_Cost) & "$"
        & Trimmed (Default_Block) & "$"
        & Trimmed (Default_Parallel) & "$"
        & Salt_Hex & "$"
        & Hex_Of (Digest);
   end Hash_New;

   function Needs_Upgrade (Stored : String) return Boolean is
   begin
      return Stored'Length > 0 and then not Starts_With_Prefix (Stored);
   end Needs_Upgrade;

   function Verify
     (UID      : String;
      Password : String;
      Stored   : String) return Boolean
   is
      Cost, Block, Parallel : Natural := 0;
      Salt_Hex, Digest_Hex  : Unbounded_String;
   begin
      if Stored'Length = 0 then
         return False;
      elsif not Starts_With_Prefix (Stored) then
         return Legacy_Matches (UID, Password, Stored);
      elsif not Split_Scrypt
        (Stored, Cost, Block, Parallel, Salt_Hex, Digest_Hex)
      then
         return False;
      end if;

      declare
         Digest  : Byte_Array (1 .. Length (Digest_Hex) / 2) := [others => 0];
         Success : Boolean;
      begin
         Derive (UID, Password, To_String (Salt_Hex),
                 Cost, Block, Parallel, Digest, Success);

         if not Success then
            return False;
         end if;

         return Stabbypossum_Password_Hash_Helpers.Constant_Time_Equal
           (Hex_Of (Digest), To_String (Digest_Hex));
      end;
   end Verify;

end Stabbypossum_Password_Hash;
