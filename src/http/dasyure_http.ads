with Dasyure_Server_Config;

with Dasyure_HTTP_Response;
with Dasyure_HTTP_Request;

package Dasyure_HTTP is
   procedure Initialize (Config : Dasyure_Server_Config.Server_Config);
   function Callback (Request : Dasyure_HTTP_Request.Data) return Dasyure_HTTP_Response.Data;
end Dasyure_HTTP;
