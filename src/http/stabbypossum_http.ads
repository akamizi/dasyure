with Stabbypossum_Server_Config;

with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

package Stabbypossum_HTTP is
   procedure Initialize (Config : Stabbypossum_Server_Config.Server_Config);
   function Callback (Request : Stabbypossum_HTTP_Request.Data) return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_HTTP;
