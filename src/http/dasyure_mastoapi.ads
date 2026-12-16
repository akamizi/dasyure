with Dasyure_HTTP_Response;
with Dasyure_HTTP_Request;

with Dasyure_Server_Config;
with Dasyure_Storage;

package Dasyure_MastoAPI is
   --  A profile image uploaded in field Name: is there one, and store
   --  it -- checked for name and size -- as a static file of User,
   --  answering its URL, or "" when it was refused.  The settings page
   --  and update_credentials store avatars and headers through these.
   function Profile_Image_Upload_Exists
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Name    : String) return Boolean;

   function Store_Profile_Image
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      User    : Dasyure_Storage.User;
      Name    : String) return String;

   function Handle_Get
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;

   function Handle_Post
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;

   function Handle_Put
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;

   function Handle_Patch
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;

   function Handle_Delete
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;
end Dasyure_MastoAPI;
