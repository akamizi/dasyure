package Stabbypossum_Inbound_Signature_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Signature_Verification_Result is
     (Signature_Verified,
      Signature_Invalid,
      Signature_Transient);

   type Actor_Key_Fetch_Result is
     (Actor_Key_Available,
      Actor_Key_Invalid,
      Actor_Key_Transient);

   function Classify_Actor_Key_Fetch
     (Status : Integer) return Actor_Key_Fetch_Result
     with
       Global => null,
       Post =>
         Classify_Actor_Key_Fetch'Result =
           (if Status in 200 .. 299 then
              Actor_Key_Available
            elsif Status = 0
              or else Status in 408 | 425 | 429
              or else Status in 500 .. 599
            then
              Actor_Key_Transient
            else
              Actor_Key_Invalid);

   function Authorized_Fetch_Fallback_Allowed
     (Status : Integer) return Boolean
     with
       Global => null,
       Post =>
         Authorized_Fetch_Fallback_Allowed'Result =
           (Status = 401 or else Status = 403);

   function Retry_Allowed
     (Result : Signature_Verification_Result) return Boolean
     with
       Global => null,
       Post =>
         Retry_Allowed'Result = (Result = Signature_Transient);

   function Actor_Key_Metadata_Valid
     (Requested_Key_ID : String;
      Declared_Key_ID  : String;
      Declared_Owner   : String;
      Actor_ID         : String) return Boolean
     with
       Global => null,
       Post =>
         Actor_Key_Metadata_Valid'Result =
           (Requested_Key_ID'Length > 0
            and then Declared_Key_ID = Requested_Key_ID
            and then Declared_Owner'Length > 0
            and then Actor_ID = Declared_Owner);
end Stabbypossum_Inbound_Signature_Helpers;
