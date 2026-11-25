package body Stabbypossum_OpenSSL_Handles is

   use type System.Address;
   use type C.long;

   function BIO_Free (Bio : System.Address) return C.int
   with Import, Convention => C, External_Name => "BIO_free";

   procedure EVP_PKEY_Free (Key : System.Address)
   with Import, Convention => C, External_Name => "EVP_PKEY_free";

   procedure EVP_PKEY_CTX_Free (Ctx : System.Address)
   with Import, Convention => C, External_Name => "EVP_PKEY_CTX_free";

   procedure EVP_MD_CTX_Free (Ctx : System.Address)
   with Import, Convention => C, External_Name => "EVP_MD_CTX_free";

   function BIO_S_Mem return System.Address
   with Import, Convention => C, External_Name => "BIO_s_mem";

   function BIO_New (Method : System.Address) return System.Address
   with Import, Convention => C, External_Name => "BIO_new";

   function BIO_Ctrl
     (Bio  : System.Address;
      Cmd  : C.int;
      Larg : C.long;
      Parg : System.Address) return C.long
   with Import, Convention => C, External_Name => "BIO_ctrl";

   --  BIO_get_mem_data is a macro over this command.
   BIO_CTRL_INFO : constant C.int := 3;

   overriding procedure Finalize (Item : in out BIO) is
   begin
      if Item.Handle /= System.Null_Address then
         declare
            Ignored : constant C.int := BIO_Free (Item.Handle);
         begin
            Item.Handle := System.Null_Address;
         end;
      end if;
   end Finalize;

   overriding procedure Finalize (Item : in out PKey) is
   begin
      if Item.Handle /= System.Null_Address then
         EVP_PKEY_Free (Item.Handle);
         Item.Handle := System.Null_Address;
      end if;
   end Finalize;

   overriding procedure Finalize (Item : in out PKey_Ctx) is
   begin
      if Item.Handle /= System.Null_Address then
         EVP_PKEY_CTX_Free (Item.Handle);
         Item.Handle := System.Null_Address;
      end if;
   end Finalize;

   overriding procedure Finalize (Item : in out MD_Ctx) is
   begin
      if Item.Handle /= System.Null_Address then
         EVP_MD_CTX_Free (Item.Handle);
         Item.Handle := System.Null_Address;
      end if;
   end Finalize;

   function New_Memory_BIO return System.Address is
     (BIO_New (BIO_S_Mem));

   function Memory_Text (Item : BIO) return String is
      Data   : aliased System.Address := System.Null_Address;
      Length : constant C.long :=
        BIO_Ctrl (Item.Handle, BIO_CTRL_INFO, 0, Data'Address);
   begin
      if Length <= 0 or else Data = System.Null_Address then
         return "";
      end if;
      declare
         Text : String (1 .. Natural (Length))
         with Import, Address => Data;
      begin
         return Text;
      end;
   end Memory_Text;

end Stabbypossum_OpenSSL_Handles;
