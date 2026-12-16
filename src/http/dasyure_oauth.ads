with Dasyure_HTTP_Response;
with Dasyure_HTTP_Request;
with Dasyure_JSON;

with Dasyure_Server_Config;

package Dasyure_OAuth is
   function App_Path
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return String;

   function Token_Path
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return String;

   function Handle_Get
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;

   function Handle_Post
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Data    : Dasyure_JSON.Value;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;
end Dasyure_OAuth;
