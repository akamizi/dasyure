with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_MastoAPI is
   --  A profile image uploaded in field Name: is there one, and store
   --  it -- checked for name and size -- as a static file of User,
   --  answering its URL, or "" when it was refused.  The settings page
   --  and update_credentials store avatars and headers through these.
   function Profile_Image_Upload_Exists
     (Request : Stabbypossum_HTTP_Request.Data;
      Payload : String;
      Name    : String) return Boolean;

   function Store_Profile_Image
     (Request : Stabbypossum_HTTP_Request.Data;
      Payload : String;
      User    : Stabbypossum_Storage.User;
      Name    : String) return String;

   function Handle_Get
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Handle_Post
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Handle_Put
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Handle_Patch
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;

   function Handle_Delete
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_MastoAPI;
