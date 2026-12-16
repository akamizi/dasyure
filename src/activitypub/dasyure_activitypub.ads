with Dasyure_HTTP_Response;
with Dasyure_HTTP_Request;

with Dasyure_Server_Config;

package Dasyure_ActivityPub is
   function Handle_Get
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;

   function Handle_Post
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;
end Dasyure_ActivityPub;
