with Dasyure_HTTP_Response;
with Dasyure_HTTP_Request;

with Dasyure_Server_Config;
with Dasyure_Storage;

package Dasyure_Webfinger is
   function Local_JRD
     (Resource : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Payload  : out Dasyure_Storage.Text) return Integer;

   function Handle
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;
end Dasyure_Webfinger;
