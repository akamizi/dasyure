--  OpenSSL objects that free themselves when they go out of scope, on
--  every way out: a return, an error, an exception.  Each holds one
--  handle, null until the caller sets it.
with Ada.Finalization;
with Interfaces.C;
with System;

package Stabbypossum_OpenSSL_Handles is

   package C renames Interfaces.C;

   type BIO is new Ada.Finalization.Limited_Controlled with record
      Handle : System.Address := System.Null_Address;
   end record;
   overriding procedure Finalize (Item : in out BIO);

   type PKey is new Ada.Finalization.Limited_Controlled with record
      Handle : aliased System.Address := System.Null_Address;
   end record;
   overriding procedure Finalize (Item : in out PKey);

   type PKey_Ctx is new Ada.Finalization.Limited_Controlled with record
      Handle : System.Address := System.Null_Address;
   end record;
   overriding procedure Finalize (Item : in out PKey_Ctx);

   type MD_Ctx is new Ada.Finalization.Limited_Controlled with record
      Handle : System.Address := System.Null_Address;
   end record;
   overriding procedure Finalize (Item : in out MD_Ctx);

   --  A BIO reading Length bytes at Buffer; the buffer must outlive it.
   function BIO_New_Mem_Buf
     (Buffer : System.Address;
      Length : C.int) return System.Address
   with Import, Convention => C, External_Name => "BIO_new_mem_buf";

   --  An empty BIO that grows in memory as it is written.
   function New_Memory_BIO return System.Address;

   --  What was written to a memory BIO.
   function Memory_Text (Item : BIO) return String;

   function PEM_Read_Bio_Private_Key
     (Bio  : System.Address;
      Key  : System.Address;
      CB   : System.Address;
      U    : System.Address) return System.Address
   with Import, Convention => C, External_Name => "PEM_read_bio_PrivateKey";

   function PEM_Read_Bio_Public_Key
     (Bio  : System.Address;
      Key  : System.Address;
      CB   : System.Address;
      U    : System.Address) return System.Address
   with Import, Convention => C, External_Name => "PEM_read_bio_PUBKEY";

   function EVP_MD_CTX_New return System.Address
   with Import, Convention => C, External_Name => "EVP_MD_CTX_new";

   function EVP_SHA256 return System.Address
   with Import, Convention => C, External_Name => "EVP_sha256";

end Stabbypossum_OpenSSL_Handles;
