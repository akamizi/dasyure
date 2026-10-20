with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Webfinger is
   function Local_JRD
     (Resource : String;
      Config   : Stabbypossum_Server_Config.Server_Config;
      Payload  : out Stabbypossum_Storage.Text) return Integer;

   function Handle
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_Webfinger;
