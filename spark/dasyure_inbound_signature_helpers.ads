package Dasyure_Inbound_Signature_Helpers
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

   --  The refusal of a key whose own actor is gone: Verify_Signature's
   --  text for that actor answering 410, word for word.  Exact, never a
   --  search in the text: a keyId whose query, or whose longer path,
   --  named another actor would otherwise pass for that actor's own.
   Gone_Prefix : constant String := "actor request error ";
   Gone_Suffix : constant String := "  410";

   function Is_Gone_Key_Error (Error, Actor : String) return Boolean is
     (Actor'Length in 1 .. 65_536
      and then Error'Length = Gone_Prefix'Length + Actor'Length
                                + Gone_Suffix'Length
      and then Error = Gone_Prefix & Actor & Gone_Suffix)
     with Global => null;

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

   --  Authorized fetch (Mastodon's Secure Mode): what a GET for an
   --  ActivityPub document gets.  Without the mode, or for a reader
   --  signed in here, what it always got.  Else only a signer whose
   --  signature verifies and whom the rules do not block; an actor's
   --  own document is the one exception, its key only, to anybody, a
   --  blocked signer too: the key is how a signature from it is
   --  checked, and giving it out is not the flags' business.
   type Fetch_Verdict is
     (Serve_Whole,      --  the document as it is
      Serve_Key_Only,   --  an actor reduced to what checks its key
      Refuse_Unsigned,  --  401
      Refuse_Signer,    --  403
      Try_Later);       --  503: the signature could not be checked now

   function Authorized_Fetch_Verdict
     (Secure_Mode    : Boolean;
      Local_Reader   : Boolean;
      Is_Actor       : Boolean;
      Signature      : Signature_Verification_Result;
      Signer_Blocked : Boolean) return Fetch_Verdict
     with
       Global => null,
       Post =>
         Authorized_Fetch_Verdict'Result =
           (if not Secure_Mode or else Local_Reader then Serve_Whole
            elsif Signature = Signature_Verified and then not Signer_Blocked
            then Serve_Whole
            elsif Is_Actor then Serve_Key_Only
            elsif Signature = Signature_Verified then Refuse_Signer
            elsif Signature = Signature_Transient then Try_Later
            else Refuse_Unsigned)
         and then
           (if Authorized_Fetch_Verdict'Result = Serve_Whole then
              not Secure_Mode or else Local_Reader
              or else (Signature = Signature_Verified
                       and then not Signer_Blocked));

   --  Where the authority of an absolute URI ends: the index of its last
   --  character, 0 when it has no "scheme://authority".
   function Origin_Last (URI : String) return Natural
     with
       Global => null,
       Pre  => URI'Last < Positive'Last,
       Post => Origin_Last'Result = 0
         or else Origin_Last'Result in URI'Range;

   --  Scheme and authority alike, ASCII case apart.  A server speaks for
   --  the ids under its own name and for no other's: an object's id must
   --  be of its author's origin, or whoever signs could take the id of a
   --  post before its owner publishes it, or write one in their name.
   function Same_Origin (Left, Right : String) return Boolean
     with
       Global => null,
       Pre  => Left'Last < Positive'Last and then Right'Last < Positive'Last;
end Dasyure_Inbound_Signature_Helpers;
