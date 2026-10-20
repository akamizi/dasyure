with Ada.Strings.Fixed;
with Interfaces.C;
with System;

package body Stabbypossum_PEM_Boundary is
   use Ada.Strings.Unbounded;
   package C renames Interfaces.C;
   use type C.int;
   use type System.Address;

   function BIO_New_Mem_Buf
     (Buffer : System.Address;
      Length : C.int) return System.Address
   with Import, Convention => C, External_Name => "BIO_new_mem_buf";

   function BIO_Free (Bio : System.Address) return C.int
   with Import, Convention => C, External_Name => "BIO_free";

   function PEM_Read_Bio_Private_Key
     (Bio  : System.Address;
      PKey : System.Address;
      CB   : System.Address;
      U    : System.Address) return System.Address
   with Import, Convention => C, External_Name => "PEM_read_bio_PrivateKey";

   function PEM_Read_Bio_Public_Key
     (Bio  : System.Address;
      PKey : System.Address;
      CB   : System.Address;
      U    : System.Address) return System.Address
   with Import, Convention => C, External_Name => "PEM_read_bio_PUBKEY";

   function EVP_PKEY_Eq
     (Left, Right : System.Address) return C.int
   with Import, Convention => C, External_Name => "EVP_PKEY_eq";

   procedure EVP_PKEY_Free (PKey : System.Address)
   with Import, Convention => C, External_Name => "EVP_PKEY_free";

   function Strip_CR (Input : String) return String is
      Result : Unbounded_String;
   begin
      for Ch of Input loop
         if Ch /= ASCII.CR then
            Append (Result, Ch);
         end if;
      end loop;

      return To_String (Result);
   end Strip_CR;

   function Crop_After_Footer (Input, Footer : String) return String is
      Marker : constant String := ASCII.LF & Footer & ASCII.LF;
      Pos    : constant Natural := Ada.Strings.Fixed.Index (Input, Marker);
   begin
      if Pos = 0 then
         return Input;
      end if;

      return Input (Input'First .. Pos + Marker'Length - 1);
   end Crop_After_Footer;

   function Normalize_Public_Key_PEM
     (Input  : String;
      Output : out Unbounded_String)
      return Stabbypossum_PEM_Helpers.PEM_Check_Result
   is
      Clean  : constant String := Crop_After_Footer
        (Strip_CR (Input), Stabbypossum_PEM_Helpers.Public_Key_Footer);
      Result : constant Stabbypossum_PEM_Helpers.PEM_Check_Result :=
        Stabbypossum_PEM_Helpers.Public_Key_PEM_Status (Clean);
   begin
      if Stabbypossum_PEM_Helpers.PEM_Accepted (Result) then
         Output := To_Unbounded_String (Clean);
      else
         Output := Null_Unbounded_String;
      end if;

      return Result;
   exception
      when others =>
         Output := Null_Unbounded_String;
         return (Status => Stabbypossum_PEM_Helpers.PEM_Bad_Body);
   end Normalize_Public_Key_PEM;

   function Normalize_Private_Key_PEM
     (Input  : String;
      Output : out Unbounded_String)
      return Stabbypossum_PEM_Helpers.PEM_Check_Result
   is
      Clean  : constant String := Crop_After_Footer
        (Strip_CR (Input), Stabbypossum_PEM_Helpers.Private_Key_Footer);
      Result : constant Stabbypossum_PEM_Helpers.PEM_Check_Result :=
        Stabbypossum_PEM_Helpers.Private_Key_PEM_Status (Clean);
   begin
      if Stabbypossum_PEM_Helpers.PEM_Accepted (Result) then
         Output := To_Unbounded_String (Clean);
      else
         Output := Null_Unbounded_String;
      end if;

      return Result;
   exception
      when others =>
         Output := Null_Unbounded_String;
         return (Status => Stabbypossum_PEM_Helpers.PEM_Bad_Body);
   end Normalize_Private_Key_PEM;

   function Key_Pair_Matches
     (Private_Key, Public_Key : String) return Boolean
   is
      Private_Copy : aliased String := Private_Key;
      Public_Copy  : aliased String := Public_Key;
      Private_Bio  : System.Address := System.Null_Address;
      Public_Bio   : System.Address := System.Null_Address;
      Private_PKey : System.Address := System.Null_Address;
      Public_PKey  : System.Address := System.Null_Address;
      Result       : Boolean := False;
   begin
      if Private_Key = ""
        or else Public_Key = ""
        or else Private_Key'Length > Natural (C.int'Last)
        or else Public_Key'Length > Natural (C.int'Last)
      then
         return False;
      end if;

      Private_Bio := BIO_New_Mem_Buf
        (Private_Copy'Address, C.int (Private_Copy'Length));
      Public_Bio := BIO_New_Mem_Buf
        (Public_Copy'Address, C.int (Public_Copy'Length));
      if Private_Bio /= System.Null_Address
        and then Public_Bio /= System.Null_Address
      then
         Private_PKey := PEM_Read_Bio_Private_Key
           (Private_Bio, System.Null_Address, System.Null_Address,
            System.Null_Address);
         Public_PKey := PEM_Read_Bio_Public_Key
           (Public_Bio, System.Null_Address, System.Null_Address,
            System.Null_Address);
         Result := Private_PKey /= System.Null_Address
           and then Public_PKey /= System.Null_Address
           and then EVP_PKEY_Eq (Private_PKey, Public_PKey) = 1;
      end if;

      if Private_PKey /= System.Null_Address then
         EVP_PKEY_Free (Private_PKey);
      end if;
      if Public_PKey /= System.Null_Address then
         EVP_PKEY_Free (Public_PKey);
      end if;
      if Private_Bio /= System.Null_Address then
         declare
            Ignored : constant C.int := BIO_Free (Private_Bio);
         begin
            null;
         end;
      end if;
      if Public_Bio /= System.Null_Address then
         declare
            Ignored : constant C.int := BIO_Free (Public_Bio);
         begin
            null;
         end;
      end if;
      return Result;
   exception
      when others =>
         if Private_PKey /= System.Null_Address then
            EVP_PKEY_Free (Private_PKey);
         end if;
         if Public_PKey /= System.Null_Address then
            EVP_PKEY_Free (Public_PKey);
         end if;
         if Private_Bio /= System.Null_Address then
            declare
               Ignored : constant C.int := BIO_Free (Private_Bio);
            begin
               null;
            end;
         end if;
         if Public_Bio /= System.Null_Address then
            declare
               Ignored : constant C.int := BIO_Free (Public_Bio);
            begin
               null;
            end;
         end if;
         return False;
   end Key_Pair_Matches;
end Stabbypossum_PEM_Boundary;
