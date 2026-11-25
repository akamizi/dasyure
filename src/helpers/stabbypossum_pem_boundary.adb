with Ada.Strings.Fixed;
with Interfaces.C;
with System;

with Stabbypossum_OpenSSL_Handles;

package body Stabbypossum_PEM_Boundary is
   use Ada.Strings.Unbounded;
   package C renames Interfaces.C;
   use type C.int;
   use type System.Address;

   function EVP_PKEY_Eq
     (Left, Right : System.Address) return C.int
   with Import, Convention => C, External_Name => "EVP_PKEY_eq";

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
      package SSL renames Stabbypossum_OpenSSL_Handles;
      Private_Copy : aliased String := Private_Key;
      Public_Copy  : aliased String := Public_Key;
      Private_Bio  : SSL.BIO;
      Public_Bio   : SSL.BIO;
      Private_PKey : SSL.PKey;
      Public_PKey  : SSL.PKey;
   begin
      if Private_Key = ""
        or else Public_Key = ""
        or else Private_Key'Length > Natural (C.int'Last)
        or else Public_Key'Length > Natural (C.int'Last)
      then
         return False;
      end if;

      Private_Bio.Handle := SSL.BIO_New_Mem_Buf
        (Private_Copy'Address, C.int (Private_Copy'Length));
      Public_Bio.Handle := SSL.BIO_New_Mem_Buf
        (Public_Copy'Address, C.int (Public_Copy'Length));
      if Private_Bio.Handle = System.Null_Address
        or else Public_Bio.Handle = System.Null_Address
      then
         return False;
      end if;

      Private_PKey.Handle := SSL.PEM_Read_Bio_Private_Key
        (Private_Bio.Handle, System.Null_Address, System.Null_Address,
         System.Null_Address);
      Public_PKey.Handle := SSL.PEM_Read_Bio_Public_Key
        (Public_Bio.Handle, System.Null_Address, System.Null_Address,
         System.Null_Address);
      return Private_PKey.Handle /= System.Null_Address
        and then Public_PKey.Handle /= System.Null_Address
        and then EVP_PKEY_Eq (Private_PKey.Handle, Public_PKey.Handle) = 1;
   exception
      when others =>
         return False;
   end Key_Pair_Matches;
end Stabbypossum_PEM_Boundary;
