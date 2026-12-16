with Ada.Strings.Unbounded;

with Dasyure_JSON;

with Dasyure_Spool_Envelope_Helpers;

package Dasyure_Spool_Envelope is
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
     (Legacy_Item     : Dasyure_JSON.Value;
      Scope           : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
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
      return Dasyure_Spool_Envelope_Helpers.Job_Kind;

   function Scope
     (Envelope : Decoded_Envelope)
      return Dasyure_Spool_Envelope_Helpers.Queue_Scope;

   function UID (Envelope : Decoded_Envelope) return String;
   function Verified_Key_ID (Envelope : Decoded_Envelope) return String;
   function Legacy_Item
     (Envelope : Decoded_Envelope) return Dasyure_JSON.Value;
   function Is_Valid (Envelope : Decoded_Envelope) return Boolean;

private
   type Decoded_Envelope is record
      Queue_Scope : Dasyure_Spool_Envelope_Helpers.Queue_Scope :=
        Dasyure_Spool_Envelope_Helpers.Unknown_Scope;
      Job_Kind : Dasyure_Spool_Envelope_Helpers.Job_Kind :=
        Dasyure_Spool_Envelope_Helpers.Unknown_Job;
      User_ID : Ada.Strings.Unbounded.Unbounded_String;
      Verified_Key : Ada.Strings.Unbounded.Unbounded_String;
      Item : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Valid : Boolean := False;
   end record;
end Dasyure_Spool_Envelope;
