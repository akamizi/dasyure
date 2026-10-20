
package Stabbypossum_HTTP_Signature_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Signed_Headers : constant String :=
     "(request-target) host digest date";

   -- Verification-side gate: an inbound signature is trusted only if the
   -- signer's own declared "headers" list covers at least the same set
   -- stabbypossum itself signs (Signed_Headers above) -- request-target, host,
   -- digest, and date. Without this, an attacker can hand-pick a minimal
   -- headers="date" list, get a technically-valid RSA signature over just
   -- that one value, and the signature says nothing about which body it
   -- was meant to authenticate. Order and surrounding whitespace in
   -- Provided_Headers don't matter; every required token must appear as a
   -- whole space-delimited token, not merely as a substring.
   function Headers_Include_Required
     (Provided_Headers : String) return Boolean
     with
       Global => null,
       Pre => Provided_Headers'Length <= 8_192;

   type Legacy_Algorithm is
     (Legacy_Algorithm_Unsupported,
      Legacy_RSA_SHA256,
      Legacy_HS2019_RSA);

   function Parse_Legacy_Algorithm
     (Value : String) return Legacy_Algorithm
     with Global => null;

   function Is_HTTP_Field_Name (Value : String) return Boolean
     with Global => null;

   function Legacy_Component_List_Valid
     (Provided_Headers : String) return Boolean
     with
       Global => null,
       Pre => Provided_Headers'Length <= 8_192;

   function Legacy_Headers_Include_Required
     (Provided_Headers : String;
      Method           : String) return Boolean
     with
       Global => null,
       Pre =>
         Provided_Headers'Length <= 8_192
         and then Method'Length <= 32;

   function Content_Length_Consistent
     (Raw_Header     : String;
      Parsed_Length  : Natural;
      Buffered_Size  : Natural;
      Payload_Length : Natural) return Boolean
     with Global => null;

   --  RFC 9421 does not require an explicit alg signature parameter.  An
   --  absent value is acceptable because the verification path still fixes
   --  the concrete operation to RSA PKCS#1 v1.5 with SHA-256 and validates it
   --  against the exact public key selected by keyid.
   function Modern_Algorithm_Supported (Value : String) return Boolean
     with Global => null;

   function Modern_Request_Coverage_Valid
     (Has_Method     : Boolean;
      Has_Authority  : Boolean;
      Has_Path       : Boolean;
      Has_Target_URI : Boolean;
      Has_Digest     : Boolean) return Boolean
     with
       Global => null,
       Post =>
         Modern_Request_Coverage_Valid'Result =
           (Has_Method
            and then Has_Digest
            and then
              (Has_Target_URI or else (Has_Authority and then Has_Path)));

   function Modern_Component_Name_Valid (Value : String) return Boolean
     with Global => null;

   function Modern_Component_Parameters_Supported
     (Name     : String;
      Has_Req  : Boolean;
      Req      : Boolean;
      Has_Tr   : Boolean;
      Tr       : Boolean;
      Has_SF   : Boolean;
      SF       : Boolean;
      Has_BS   : Boolean;
      BS       : Boolean;
      Has_Key  : Boolean;
      Has_Name : Boolean) return Boolean
     with Global => null;

   function Signing_String
     (Lowercase_Method : String;
      Request_Target   : String;
      Host             : String;
      Digest           : String;
      HTTP_Date        : String) return String
   with
     Global => null,
     Pre =>
       Lowercase_Method'Length <= 16
       and then Request_Target'Length <= 8_192
       and then Host'Length <= 1_024
       and then Digest'Length <= 256
       and then HTTP_Date'Length <= 64;

   function Signature_Header_Value
     (Key_ID    : String;
      Signature : String) return String
   with
     Global => null,
     Pre =>
       Key_ID'Length <= 8_192
       and then Signature'Length <= 8_192;
end Stabbypossum_HTTP_Signature_Helpers;
