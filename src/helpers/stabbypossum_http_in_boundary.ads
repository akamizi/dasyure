with Stabbypossum_HTTP_Request;
with Stabbypossum_JSON;

with Stabbypossum_HTTP_In_Helpers;

package Stabbypossum_HTTP_In_Boundary is
   function Check_Request_Body
     (Request     : Stabbypossum_HTTP_Request.Data;
      Kind        : Stabbypossum_HTTP_In_Helpers.Request_Body_Kind;
      Context     : String;
      Event       : String;
      Allow_Empty : Boolean := False)
      return Stabbypossum_HTTP_In_Helpers.Inbound_Check_Result;

   function Post_Parameter
     (Request                   : Stabbypossum_HTTP_Request.Data;
      Payload                   : String;
      JSON                      : Stabbypossum_JSON.Value;
      Name                      : String;
      Fallback_Request_For_Form : Boolean := True) return String;

   function Post_Parameters
     (Request                   : Stabbypossum_HTTP_Request.Data;
      Payload                   : String;
      JSON                      : Stabbypossum_JSON.Value;
      Name                      : String;
      Separator                 : Character;
      Fallback_Request_For_Form : Boolean := True) return String;

   --  Ephemeral verification input.  This object may contain the Signature
   --  header while it is in memory; the durable spool encoder applies its
   --  strict request-field allowlist before publication.
   function ActivityPub_Request_Snapshot
     (Request : Stabbypossum_HTTP_Request.Data;
      Payload : String) return Stabbypossum_JSON.Value;

   --  Secret-free, closed request projection suitable for an acquired spool
   --  envelope after the signature over Payload has been verified.  Unlike
   --  ActivityPub_Request_Snapshot this deliberately excludes Signature,
   --  Authorization, Cookie and all derived authentication material.
   function Durable_ActivityPub_Request_Snapshot
     (Request : Stabbypossum_HTTP_Request.Data) return Stabbypossum_JSON.Value;
end Stabbypossum_HTTP_In_Boundary;
