with Dasyure_Payload_Limits_Helpers;

package Dasyure_HTTP_In_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Content_Type_Length    : constant Natural := 256;
   Max_Accept_Length          : constant Natural := 1024;
   Max_Activity_JSON_Length   : constant Natural :=
     Dasyure_Payload_Limits_Helpers.Max_ActivityPub_Message_Bytes;
   Max_Generic_JSON_Length    : constant Natural := 1_048_576;
   Max_Form_Length            : constant Natural := 524_288;
   Max_Text_Length            : constant Natural := 1_048_576;
   Max_Multipart_Length       : constant Natural := 67_108_864;

   type Request_Body_Kind is
     (ActivityPub_JSON_Request,
      Mastodon_API_Request,
      Generic_JSON_Request,
      Form_Request,
      Multipart_Request,
      Text_Request);

   type Inbound_Check_Status is
     (Inbound_OK,
      Inbound_Missing_Content_Type,
      Inbound_Bad_Content_Type,
      Inbound_Too_Large,
      Inbound_Empty_Body);

   type Inbound_Check_Result is record
      Status : Inbound_Check_Status := Inbound_Bad_Content_Type;
   end record;

   function Inbound_Accepted
     (Result : Inbound_Check_Result) return Boolean
   with
     Global => null,
     Post => Inbound_Accepted'Result = (Result.Status = Inbound_OK);

   function Has_Control_Character (Value : String) return Boolean
     with Global => null;

   function Is_JSON_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_Activity_JSON_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_Activity_JSON_Accept_Header (Value : String) return Boolean
     with Global => null;

   function Has_Activity_JSON_Accept_Fragment (Value : String) return Boolean
     with Global => null;

   function Is_Form_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_Multipart_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_Text_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_Allowed_Content_Type
     (Content_Type : String;
      Kind         : Request_Body_Kind) return Boolean
   with Global => null;

   function Max_Body_Length
     (Content_Type : String;
      Kind         : Request_Body_Kind) return Natural
   with Global => null;

   --  The most body bytes libmicrohttpd may buffer for this request, before
   --  it reads any of them.  It is decided from the method, the configured
   --  URL prefix, the target path and the Content-Type, matching the limits
   --  the handlers check once the body has arrived.  Multipart uploads are
   --  allowed only on the endpoints that consume uploaded files; elsewhere
   --  the result is zero so admission refuses the request with 415 before
   --  buffering it.  An absent or unrecognised Content-Type gets the generic
   --  JSON cap and is left for the handler to reject as before.
   function Request_Body_Limit
     (Method       : String;
      Target       : String;
      Content_Type : String;
      Prefix       : String := "") return Natural
   with Global => null;

   function Check_Inbound_Body
     (Content_Type : String;
      Body_Length  : Natural;
      Kind         : Request_Body_Kind;
      Allow_Empty  : Boolean := False) return Inbound_Check_Result
   with
     Global => null,
     Post =>
       (if Inbound_Accepted (Check_Inbound_Body'Result) then
          (if Allow_Empty and then Body_Length = 0 then True
           else
             Is_Allowed_Content_Type (Content_Type, Kind)
             and then Body_Length <= Max_Body_Length (Content_Type, Kind)
             and then Body_Length > 0));

   --  ActivityPub inboxes belong only to the configured canonical host.
   --  WebFinger aliases are discovery names, not alternate ActivityPub
   --  authorities.  Ports and DNS presentation differences are normalized
   --  before comparison so test/runtime listeners remain portable.
   function Is_Canonical_ActivityPub_Host
     (Request_Host   : String;
      Canonical_Host : String) return Boolean
   with Global => null;
end Dasyure_HTTP_In_Helpers;
