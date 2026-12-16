with Dasyure_HTTP_Request;
with Dasyure_JSON;

with Dasyure_HTTP_In_Helpers;

package Dasyure_HTTP_In_Boundary is
   function Check_Request_Body
     (Request     : Dasyure_HTTP_Request.Data;
      Kind        : Dasyure_HTTP_In_Helpers.Request_Body_Kind;
      Context     : String;
      Event       : String;
      Allow_Empty : Boolean := False)
      return Dasyure_HTTP_In_Helpers.Inbound_Check_Result;

   function Post_Parameter
     (Request                   : Dasyure_HTTP_Request.Data;
      Payload                   : String;
      JSON                      : Dasyure_JSON.Value;
      Name                      : String;
      Fallback_Request_For_Form : Boolean := True) return String;

   function Post_Parameters
     (Request                   : Dasyure_HTTP_Request.Data;
      Payload                   : String;
      JSON                      : Dasyure_JSON.Value;
      Name                      : String;
      Separator                 : Character;
      Fallback_Request_For_Form : Boolean := True) return String;

   --  Ephemeral verification input.  This object may contain the Signature
   --  header while it is in memory; the durable spool encoder applies its
   --  strict request-field allowlist before publication.
   function ActivityPub_Request_Snapshot
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String) return Dasyure_JSON.Value;

   --  Secret-free, closed request projection suitable for an acquired spool
   --  envelope after the signature over Payload has been verified.  Unlike
   --  ActivityPub_Request_Snapshot this deliberately excludes Signature,
   --  Authorization, Cookie and all derived authentication material.
   function Durable_ActivityPub_Request_Snapshot
     (Request : Dasyure_HTTP_Request.Data) return Dasyure_JSON.Value;
end Dasyure_HTTP_In_Boundary;
