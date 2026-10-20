package Stabbypossum_RSA_Verification is
   --  Verify an RSA PKCS#1 SHA-256 signature encoded as base64.  Every native
   --  OpenSSL resource acquired by this operation is owned by a finalization
   --  guard, including on malformed-key and initialization failures.
   function Verify
     (Public_Key : String;
      Data       : String;
      Signature  : String) return Boolean;

   --  Component regression for the native-resource boundary.  It covers a
   --  valid signature, an invalid signature, repeated malformed PEM input and
   --  a forced failure after all three OpenSSL resources have been acquired.
   --  Resource accounting is enabled only for the duration of this test.
   function Resource_Lifetime_Selftest return Boolean;
end Stabbypossum_RSA_Verification;
