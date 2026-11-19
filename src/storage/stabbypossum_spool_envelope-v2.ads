with Ada.Strings.Unbounded;

with Stabbypossum_JSON;

with Stabbypossum_Sanitization_Helpers;
with Stabbypossum_Spool_Helpers;

package Stabbypossum_Spool_Envelope.V2 is
   type Envelope_Status is
     (Envelope_OK,
      Control_Too_Large,
      Invalid_UTF8,
      Invalid_JSON,
      Invalid_Root,
      Duplicate_JSON_Key,
      JSON_Depth_Exceeded,
      JSON_Node_Exceeded,
      JSON_Member_Exceeded,
      JSON_Array_Exceeded,
      JSON_Name_Exceeded,
      JSON_String_Exceeded,
      Invalid_Field_Set,
      Missing_Required_Field,
      Wrong_Field_Type,
      Invalid_Schema,
      Invalid_State_Envelope,
      Invalid_Queue_ID,
      Invalid_Logical_ID,
      Invalid_Scope,
      Unknown_Kind,
      Invalid_User_Reference,
      Invalid_Source,
      Invalid_Auth_Context,
      Invalid_Timestamp,
      Invalid_Retry_Count,
      Invalid_Sanitization_Metadata,
      Invalid_Last_Result,
      Invalid_Base64,
      Raw_Hash_Mismatch,
      Invalid_Request,
      Invalid_Job_Data,
      Forbidden_Field,
      Invalid_URI,
      Invalid_Host,
      Invalid_Activity,
      Operational_Error);

   type Decoded_Envelope is private;

   --  Build the acquired representation from exact, already authenticated
   --  bytes.  Body is encoded without normalization; no secret headers are
   --  accepted because Request must match the closed request projection.
   procedure Encode_Acquired
     (State                 : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Queue_ID              : String;
      Logical_ID            : String;
      Scope                 : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
      UID                   : String;
      Source                : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      Verified_Key_ID       : String;
      Created_Us            : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Due_Us                : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Sanitization_Attempts : Natural;
      Last_Result           : Stabbypossum_Sanitization_Helpers.Last_Result;
      Content_Type          : String;
      Raw_Body              : String;
      Request               : Stabbypossum_JSON.Value;
      Payload               : out Ada.Strings.Unbounded.Unbounded_String;
      Status                : out Envelope_Status);

   --  Build one canonical schema-2 control after kind-specific validation.
   procedure Encode_Canonical
     (State                 : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Queue_ID              : String;
      Logical_ID            : String;
      Scope                 : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
      Kind                  : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      UID                   : String;
      Source                : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      Verified_Key_ID       : String;
      Created_Us            : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Due_Us                : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Retry_Count           : Natural;
      Sanitization_Attempts : Natural;
      Last_Result           : Stabbypossum_Sanitization_Helpers.Last_Result;
      Data                  : Stabbypossum_JSON.Value;
      Payload               : out Ada.Strings.Unbounded.Unbounded_String;
      Status                : out Envelope_Status;
      --  Written only when not empty, and only if it is a valid one.
      Last_Error            : String := "");

   --  Expected_Queue_ID is the identifier parsed from the control filename.
   --  It is mandatory at a disk boundary and may be empty only in a codec
   --  unit test that has no path.
   procedure Decode
     (Payload           : String;
      State             : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Expected_Queue_ID : String;
      Envelope          : out Decoded_Envelope;
      Status            : out Envelope_Status);

   function Is_Valid (Envelope : Decoded_Envelope) return Boolean;
   function Form
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Envelope_Helpers.Envelope_Form;
   function Source
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
   function Scope
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
   function Kind
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   function Queue_ID (Envelope : Decoded_Envelope) return String;
   function Logical_ID (Envelope : Decoded_Envelope) return String;
   function UID (Envelope : Decoded_Envelope) return String;
   function Verified_Key_ID (Envelope : Decoded_Envelope) return String;
   function Created_Us
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Helpers.V2_Timestamp;
   function Due_Us
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Helpers.V2_Timestamp;
   function Retry_Count (Envelope : Decoded_Envelope) return Natural;
   function Sanitization_Attempts
     (Envelope : Decoded_Envelope) return Natural;
   function Last_Result
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Sanitization_Helpers.Last_Result;
   --  "" when the control carries none.
   function Last_Error (Envelope : Decoded_Envelope) return String;
   function Content_Type (Envelope : Decoded_Envelope) return String;
   function Raw_Body (Envelope : Decoded_Envelope) return String;
   function Request
     (Envelope : Decoded_Envelope) return Stabbypossum_JSON.Value;
   function Data
     (Envelope : Decoded_Envelope) return Stabbypossum_JSON.Value;

   --  The lane of a destination, from a URL or a bare host: the host is
   --  read without scheme, port or trailing dot, so one server is one
   --  lane however its addresses are written.
   function Lane_Of_Destination
     (URL_Or_Host : String) return Stabbypossum_Spool_Helpers.V2_Lane;

   --  The machine a last error names: "<reason> <host>", the note the
   --  outbound HTTP layer leaves for work that could not reach it.
   function Host_Of_Last_Error (Text : String) return String;

   --  The lane this control leaves by, or waits in: a delivery's is its
   --  inbox's host, other work's the machine its last error names.
   function Destination_Lane
     (Envelope : Decoded_Envelope) return Stabbypossum_Spool_Helpers.V2_Lane;

private
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type Decoded_Envelope is record
      Valid                 : Boolean := False;
      Envelope_Form         : Stabbypossum_Spool_Envelope_Helpers.Envelope_Form :=
        Stabbypossum_Spool_Envelope_Helpers.Unknown_Form;
      Envelope_Source       : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source :=
        Stabbypossum_Spool_Envelope_Helpers.Unknown_Source;
      Queue_Scope           : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope :=
        Stabbypossum_Spool_Envelope_Helpers.Unknown_Scope;
      Job_Kind              : Stabbypossum_Spool_Envelope_Helpers.Job_Kind :=
        Stabbypossum_Spool_Envelope_Helpers.Unknown_Job;
      Physical_ID           : Text;
      Semantic_ID           : Text;
      User_ID               : Text;
      Verified_Key          : Text;
      Created               : Stabbypossum_Spool_Helpers.V2_Timestamp := 0;
      Due                   : Stabbypossum_Spool_Helpers.V2_Timestamp := 0;
      Retries               : Natural := 0;
      Sanitization_Tries    : Natural := 0;
      Result                : Stabbypossum_Sanitization_Helpers.Last_Result :=
        Stabbypossum_Sanitization_Helpers.Result_None;
      Error_Text            : Text;
      Raw_Content_Type      : Text;
      Raw_Bytes             : Text;
      Request_Projection    : Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Create_Null;
      Canonical_Data        : Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Create_Null;
   end record;
end Stabbypossum_Spool_Envelope.V2;
