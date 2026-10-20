with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;

package Stabbypossum_Sanitization_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_ActivityPub_Raw_Body_Bytes  : constant Positive := 262_144;
   Max_Durable_Control_Bytes       : constant Positive := 524_288;
   Max_JSON_Depth                  : constant Positive := 64;
   Max_JSON_Nodes                  : constant Positive := 32_768;
   Max_Object_Members              : constant Positive := 4_096;
   Max_Array_Elements              : constant Positive := 4_096;
   Max_Member_Name_Bytes           : constant Positive := 256;
   Max_String_Value_Bytes          : constant Positive := 65_536;
   Max_Acquired_Base64_Bytes       : constant Positive := 349_528;
   Max_Absolute_URI_Bytes          : constant Positive := 4_096;
   Max_Local_UID_Bytes             : constant Positive := 128;
   Max_Verified_Key_ID_Bytes       : constant Positive := 4_096;
   Max_Audience_Entries            : constant Positive := 2_048;
   Max_Tag_Entries                 : constant Positive := 1_024;
   Max_Attachment_Entries          : constant Positive := 256;
   Max_Sanitization_Attempts       : constant Positive := 3;
   Max_Quarantine_Reason_Bytes     : constant Positive := 256;

   Max_Global_Acquired_Files       : constant Positive := 10_000;
   Max_Global_Acquired_Bytes       : constant Positive := 1_073_741_824;
   Max_Authority_Acquired_Files    : constant Positive := 512;
   Max_Authority_Acquired_Bytes    : constant Positive := 134_217_728;

   type Sanitization_Limit is
     (Raw_Body_Limit,
      Durable_Control_Limit,
      JSON_Depth_Limit,
      JSON_Node_Limit,
      Object_Member_Limit,
      Array_Element_Limit,
      Member_Name_Limit,
      String_Value_Limit,
      Acquired_Base64_Limit,
      Absolute_URI_Limit,
      Local_UID_Limit,
      Verified_Key_ID_Limit,
      Audience_Entry_Limit,
      Tag_Entry_Limit,
      Attachment_Entry_Limit,
      Quarantine_Reason_Limit);

   type Last_Result is
     (Result_None,
      Invalid_Control_Name,
      Invalid_Envelope,
      Invalid_State_Envelope,
      Invalid_Base64,
      Raw_Hash_Mismatch,
      Invalid_UTF8,
      Invalid_JSON,
      Duplicate_JSON_Key,
      JSON_Depth_Exceeded,
      JSON_Node_Exceeded,
      JSON_Member_Exceeded,
      JSON_Array_Exceeded,
      JSON_Name_Exceeded,
      JSON_String_Exceeded,
      Invalid_Source,
      Invalid_Auth_Context,
      Scope_Kind_Mismatch,
      Missing_Required_Field,
      Wrong_Field_Type,
      Forbidden_Field,
      Invalid_URI,
      Invalid_Host,
      Invalid_Activity,
      Control_Too_Large,
      Sanitization_Attempts_Exhausted,
      Business_Transient,
      Business_Permanent,
      Business_Invalid,
      Business_Exhausted);

   type Admission_Status is
     (Admission_Accepted,
      Admission_Invalid_Control_Size,
      Admission_Source_Full,
      Admission_Global_Full);

   type Sanitization_Attempt is record
      Valid : Boolean;
      Value : Natural;
   end record;

   function Limit_Value (Limit : Sanitization_Limit) return Positive
     with Global => null;

   function Within_Limit
     (Value : Natural;
      Limit : Sanitization_Limit) return Boolean
     with
       Global => null,
       Post => Within_Limit'Result = (Value <= Limit_Value (Limit));

   function Last_Result_Name (Result : Last_Result) return String
     with Global => null;

   function Parse_Last_Result (Name : String) return Last_Result
     with Global => null;

   function Valid_Last_Result_Name (Name : String) return Boolean
     with Global => null;

   function Is_Sanitization_Failure (Result : Last_Result) return Boolean
     with Global => null;

   function Decide_Admission
     (Global_Files       : Natural;
      Global_Bytes       : Natural;
      Authority_Files    : Natural;
      Authority_Bytes    : Natural;
      New_Control_Bytes  : Natural) return Admission_Status
     with Global => null;

   --  Canonical quota key derived from an already verified HTTP key ID.
   --  The result is the lowercase host plus its effective port; omitted
   --  HTTPS and HTTP ports become 443 and 80 respectively.  An empty result
   --  means that the key ID has no admissible authority.
   function Admission_Authority (Verified_Key_ID : String) return String
     with
       Global => null,
       Pre => Verified_Key_ID'Length <= Max_Verified_Key_ID_Bytes,
       Post => Admission_Authority'Result'Length <= 259;

   function Next_Sanitization_Attempt
     (Current : Natural) return Sanitization_Attempt
     with Global => null;

   function Charges_Raw_Admission
     (Form  : Stabbypossum_Spool_Envelope_Helpers.Envelope_Form;
      State : Stabbypossum_Spool_Helpers.V2_Spool_State) return Boolean
     with Global => null;
end Stabbypossum_Sanitization_Helpers;
