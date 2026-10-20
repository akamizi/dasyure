with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;
with Stabbypossum_JSON;

with Stabbypossum_Server_Config;

package Stabbypossum_OAuth is
   function App_Path
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return String;

   function Token_Path
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return String;

   function Handle_Get
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Handle_Post
     (Request : Stabbypossum_HTTP_Request.Data;
      Payload : String;
      Data    : Stabbypossum_JSON.Value;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_OAuth;
