package Stabbypossum_Keystore_IO is
   function Exists
     (Base      : String;
      Wallet_ID : String) return Boolean;

   function Create
     (Base      : String;
      Wallet_ID : String;
      Password  : String) return Boolean;

   function Delete
     (Base      : String;
      Wallet_ID : String) return Boolean;

   function Add_Key_Value
     (Base      : String;
      Wallet_ID : String;
      Password  : String;
      Key       : String;
      Value     : String) return Boolean;

   function Remove_Key_Value
     (Base      : String;
      Wallet_ID : String;
      Password  : String;
      Key       : String) return Boolean;

   function Read_Key_Value
     (Base      : String;
      Wallet_ID : String;
      Password  : String;
      Key       : String) return String;
end Stabbypossum_Keystore_IO;
