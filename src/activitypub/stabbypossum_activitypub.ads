with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;

package Stabbypossum_ActivityPub is
   function Handle_Get
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Handle_Post
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_ActivityPub;
