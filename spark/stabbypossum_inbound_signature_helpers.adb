package body Stabbypossum_Inbound_Signature_Helpers
  with SPARK_Mode
is
   function Classify_Actor_Key_Fetch
     (Status : Integer) return Actor_Key_Fetch_Result
   is
   begin
      if Status in 200 .. 299 then
         return Actor_Key_Available;
      elsif Status = 0
        or else Status in 408 | 425 | 429
        or else Status in 500 .. 599
      then
         return Actor_Key_Transient;
      else
         return Actor_Key_Invalid;
      end if;
   end Classify_Actor_Key_Fetch;

   function Authorized_Fetch_Fallback_Allowed
     (Status : Integer) return Boolean
   is
   begin
      return Status = 401 or else Status = 403;
   end Authorized_Fetch_Fallback_Allowed;

   function Retry_Allowed
     (Result : Signature_Verification_Result) return Boolean
   is
   begin
      return Result = Signature_Transient;
   end Retry_Allowed;

   function Actor_Key_Metadata_Valid
     (Requested_Key_ID : String;
      Declared_Key_ID  : String;
      Declared_Owner   : String;
      Actor_ID         : String) return Boolean
   is
   begin
      return
        Requested_Key_ID'Length > 0
        and then Declared_Key_ID = Requested_Key_ID
        and then Declared_Owner'Length > 0
        and then Actor_ID = Declared_Owner;
   end Actor_Key_Metadata_Valid;

   function Authorized_Fetch_Verdict
     (Secure_Mode    : Boolean;
      Local_Reader   : Boolean;
      Is_Actor       : Boolean;
      Signature      : Signature_Verification_Result;
      Signer_Blocked : Boolean) return Fetch_Verdict
   is
   begin
      if not Secure_Mode or else Local_Reader then
         return Serve_Whole;
      elsif Signature = Signature_Verified and then not Signer_Blocked then
         return Serve_Whole;
      elsif Is_Actor then
         return Serve_Key_Only;
      elsif Signature = Signature_Verified then
         return Refuse_Signer;
      elsif Signature = Signature_Transient then
         return Try_Later;
      else
         return Refuse_Unsigned;
      end if;
   end Authorized_Fetch_Verdict;
end Stabbypossum_Inbound_Signature_Helpers;
