with Ada.Finalization;

with Dasyure_Base64;

with Interfaces.C;
with System;

package body Dasyure_RSA_Verification is
   package C renames Interfaces.C;

   use type C.int;
   use type System.Address;

   function BIO_New_Mem_Buf
     (Buf : System.Address;
      Len : C.int) return System.Address
   with Import, Convention => C, External_Name => "BIO_new_mem_buf";

   function BIO_Free (Bio : System.Address) return C.int
   with Import, Convention => C, External_Name => "BIO_free";

   function PEM_Read_Bio_PUBKEY
     (Bio  : System.Address;
      PKey : System.Address;
      Cb   : System.Address;
      U    : System.Address) return System.Address
   with Import, Convention => C, External_Name => "PEM_read_bio_PUBKEY";

   function EVP_MD_CTX_New return System.Address
   with Import, Convention => C, External_Name => "EVP_MD_CTX_new";

   procedure EVP_MD_CTX_Free (Ctx : System.Address)
   with Import, Convention => C, External_Name => "EVP_MD_CTX_free";

   function EVP_SHA256 return System.Address
   with Import, Convention => C, External_Name => "EVP_sha256";

   function EVP_DigestVerifyInit
     (Ctx    : System.Address;
      PCtx   : System.Address;
      Typ    : System.Address;
      Engine : System.Address;
      PKey   : System.Address) return C.int
   with Import, Convention => C, External_Name => "EVP_DigestVerifyInit";

   function EVP_DigestVerifyUpdate
     (Ctx  : System.Address;
      Data : System.Address;
      Cnt  : C.size_t) return C.int
   with Import, Convention => C, External_Name => "EVP_DigestVerifyUpdate";

   function EVP_DigestVerifyFinal
     (Ctx    : System.Address;
      Sig    : System.Address;
      Siglen : C.size_t) return C.int
   with Import, Convention => C, External_Name => "EVP_DigestVerifyFinal";

   procedure EVP_PKEY_Free (PKey : System.Address)
   with Import, Convention => C, External_Name => "EVP_PKEY_free";

   protected Resource_Observation is
      procedure Start;
      procedure Acquired;
      procedure Released;
      procedure Finish
        (Balanced : out Boolean;
         Saw_All  : out Boolean);
   private
      Enabled       : Boolean := False;
      Live          : Natural := 0;
      Peak          : Natural := 0;
      Invalid_Event : Boolean := False;
   end Resource_Observation;

   protected body Resource_Observation is
      procedure Start is
      begin
         Enabled := True;
         Live := 0;
         Peak := 0;
         Invalid_Event := False;
      end Start;

      procedure Acquired is
      begin
         if Enabled then
            if Live = Natural'Last then
               Invalid_Event := True;
            else
               Live := Live + 1;
               if Live > Peak then
                  Peak := Live;
               end if;
            end if;
         end if;
      end Acquired;

      procedure Released is
      begin
         if Enabled then
            if Live = 0 then
               Invalid_Event := True;
            else
               Live := Live - 1;
            end if;
         end if;
      end Released;

      procedure Finish
        (Balanced : out Boolean;
         Saw_All  : out Boolean) is
      begin
         Balanced := Live = 0 and then not Invalid_Event;
         Saw_All := Peak = 3;
         Enabled := False;
      end Finish;
   end Resource_Observation;

   type Native_Resource_Guard is
     new Ada.Finalization.Limited_Controlled with record
      Bio  : System.Address := System.Null_Address;
      PKey : System.Address := System.Null_Address;
      Ctx  : System.Address := System.Null_Address;
   end record;

   overriding procedure Finalize (Guard : in out Native_Resource_Guard);

   overriding procedure Finalize (Guard : in out Native_Resource_Guard) is
   begin
      if Guard.Ctx /= System.Null_Address then
         EVP_MD_CTX_Free (Guard.Ctx);
         Guard.Ctx := System.Null_Address;
         Resource_Observation.Released;
      end if;
      if Guard.PKey /= System.Null_Address then
         EVP_PKEY_Free (Guard.PKey);
         Guard.PKey := System.Null_Address;
         Resource_Observation.Released;
      end if;
      if Guard.Bio /= System.Null_Address then
         declare
            Ignored : constant C.int := BIO_Free (Guard.Bio);
         begin
            Guard.Bio := System.Null_Address;
            Resource_Observation.Released;
         end;
      end if;
   end Finalize;

   function Verify_Internal
     (Public_Key : String;
      Data       : String;
      Signature  : String) return Boolean
   is
      Key_Buffer : aliased String := Public_Key & ASCII.NUL;
      Data_Buffer : aliased String := Data;
      Sig_Buffer : aliased String := Dasyure_Base64.Decode_Compatible (Signature);
      Guard : Native_Resource_Guard;
   begin
      Guard.Bio := BIO_New_Mem_Buf
        (Key_Buffer'Address, C.int (Public_Key'Length));
      if Guard.Bio = System.Null_Address then
         return False;
      end if;
      Resource_Observation.Acquired;

      Guard.PKey := PEM_Read_Bio_PUBKEY
        (Guard.Bio, System.Null_Address, System.Null_Address,
         System.Null_Address);
      if Guard.PKey = System.Null_Address then
         return False;
      end if;
      Resource_Observation.Acquired;

      Guard.Ctx := EVP_MD_CTX_New;
      if Guard.Ctx = System.Null_Address then
         return False;
      end if;
      Resource_Observation.Acquired;

      if EVP_DigestVerifyInit
          (Guard.Ctx, System.Null_Address, EVP_SHA256, System.Null_Address,
           Guard.PKey) <= 0
        or else EVP_DigestVerifyUpdate
          (Guard.Ctx, Data_Buffer'Address, C.size_t (Data'Length)) <= 0
      then
         return False;
      end if;

      return EVP_DigestVerifyFinal
        (Guard.Ctx, Sig_Buffer'Address, C.size_t (Sig_Buffer'Length)) = 1;
   exception
      when others =>
         return False;
   end Verify_Internal;

   function Verify
     (Public_Key : String;
      Data       : String;
      Signature  : String) return Boolean is
   begin
      return Verify_Internal
        (Public_Key, Data, Signature);
   exception
      when others =>
         -- Also contains failures while elaborating Verify_Internal's
         -- buffers, before that function's handled sequence begins.
         return False;
   end Verify;

   function Resource_Lifetime_Selftest return Boolean is
      --  The embedded signature was made over this exact legacy string;
      --  changing it would invalidate the fixed test vector.
      Data : constant String := "stabbypossum-rsa-resource-test";
      Public_Key : constant String :=
        "-----BEGIN PUBLIC KEY-----" & ASCII.LF
        & "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQCcyCWYs8YCytRkpKEF7qmqbNX0"
        & ASCII.LF
        & "u3Q2/xnzzp9c4GVSffH+0f3am6wYwx5HOawqL7bi1k+GYRrOePHHI55Qrc9KmJ8X"
        & ASCII.LF
        & "Qf5egga0HK7Q3Yg4nlJVX51TirNO+eo9A7x+S9XKw5bjkmSANj9JnLqSkCpvr7vg"
        & ASCII.LF
        & "Izuo5RAE9BTWd5nM/QIDAQAB" & ASCII.LF
        & "-----END PUBLIC KEY-----" & ASCII.LF;
      Signature : constant String :=
        "DJNKaxECb+0/rLgPHV3o0SXIjFGoKSzL/QpDMeSF9pvDiBC21iXHQlH+EjTUxgkp"
        & "5U4Bb9Pp2v5XigmvRNkK6rSCABXutWdB/9pPoe5KB+9k3HYrTV/LzcfG17QDxOjla"
        & "I4NMk/ZRKL/BwyKIUkIC4Klq9hHPV/5TeRk9mUSZSM=";
      Init_Failure_Key : constant String :=
        "-----BEGIN PUBLIC KEY-----" & ASCII.LF
        & "MCowBQYDK2VwAyEA17xf1jAQZ5p3Lmc+4AbzNRKrYbcD8AESdASYZGezCeg="
        & ASCII.LF
        & "-----END PUBLIC KEY-----" & ASCII.LF;
      Invalid_Signature : String := Signature;
      Balanced : Boolean := False;
      Saw_All  : Boolean := False;
      Result   : Boolean := True;
   begin
      Invalid_Signature (Invalid_Signature'First) :=
        (if Invalid_Signature (Invalid_Signature'First) = 'A' then 'B' else 'A');
      Resource_Observation.Start;

      Result := Verify_Internal
        (Public_Key, Data, Signature);
      -- Keep the existing wire compatibility when removing AWS.Translator.
      -- Cryptographic verification, not spelling of base64, authenticates it.
      declare
         URL_Signature : String := Signature;
         Trailing_Bits : String := Signature;
      begin
         for Ch of URL_Signature loop
            if Ch = '+' then Ch := '-';
            elsif Ch = '/' then Ch := '_';
            end if;
         end loop;
         Trailing_Bits (Trailing_Bits'Last - 1) := 'N';
         Result := Result and then Verify_Internal
           (Public_Key, Data, URL_Signature (URL_Signature'First .. URL_Signature'Last - 1));
         Result := Result and then Verify_Internal
           (Public_Key, Data, ASCII.LF & Signature (1 .. 30) & "! " & Signature (31 .. Signature'Last));
         Result := Result and then Verify_Internal (Public_Key, Data, Trailing_Bits);
         Result := Result and then not Verify (Public_Key, Data, "====");
      end;
      declare
         Rejected : constant Boolean := not Verify_Internal
           (Public_Key, Data, Invalid_Signature);
      begin
         Result := Result and then Rejected;
      end;
      for Attempt in 1 .. 64 loop
         declare
            Rejected : constant Boolean := not Verify_Internal
              ("not a PEM key", Data, Signature);
         begin
            Result := Result and then Rejected;
         end;
      end loop;
      declare
         Rejected : constant Boolean := not Verify_Internal
           (Init_Failure_Key, Data, Signature);
      begin
         Result := Result and then Rejected;
      end;

      Resource_Observation.Finish (Balanced, Saw_All);
      return Result and then Balanced and then Saw_All;
   exception
      when others =>
         Resource_Observation.Finish (Balanced, Saw_All);
         return False;
   end Resource_Lifetime_Selftest;
end Dasyure_RSA_Verification;
