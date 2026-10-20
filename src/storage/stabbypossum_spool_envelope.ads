with Ada.Strings.Unbounded;

with Stabbypossum_JSON;

with Stabbypossum_Spool_Envelope_Helpers;

package Stabbypossum_Spool_Envelope is
   type Envelope_Status is
     (Envelope_OK,
      Invalid_JSON,
      Invalid_Schema,
      Invalid_Scope,
      Unknown_Kind,
      Missing_User_Reference,
      Unverified_Input,
      Secret_Material_Rejected,
      Kind_Mismatch);

   type Decoded_Envelope is private;

   procedure Encode
     (Legacy_Item     : Stabbypossum_JSON.Value;
      Scope           : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
      UID             : String;
      Verified_Key_ID : String;
      Payload         : out Ada.Strings.Unbounded.Unbounded_String;
      Status          : out Envelope_Status);

   procedure Decode
     (Payload  : String;
      Envelope : out Decoded_Envelope;
      Status   : out Envelope_Status);

   function Kind
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Envelope_Helpers.Job_Kind;

   function Scope
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;

   function UID (Envelope : Decoded_Envelope) return String;
   function Verified_Key_ID (Envelope : Decoded_Envelope) return String;
   function Legacy_Item
     (Envelope : Decoded_Envelope) return Stabbypossum_JSON.Value;
   function Is_Valid (Envelope : Decoded_Envelope) return Boolean;

private
   type Decoded_Envelope is record
      Queue_Scope : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope :=
        Stabbypossum_Spool_Envelope_Helpers.Unknown_Scope;
      Job_Kind : Stabbypossum_Spool_Envelope_Helpers.Job_Kind :=
        Stabbypossum_Spool_Envelope_Helpers.Unknown_Job;
      User_ID : Ada.Strings.Unbounded.Unbounded_String;
      Verified_Key : Ada.Strings.Unbounded.Unbounded_String;
      Item : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Valid : Boolean := False;
   end record;
end Stabbypossum_Spool_Envelope;
