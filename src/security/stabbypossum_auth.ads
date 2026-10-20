with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Auth is
   function Check_Password
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String;
      Hash     : String;
      Cookie   : String) return Boolean;

   function Login
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config) return Boolean;

   procedure Set_UI_Session
     (Response : in out Stabbypossum_HTTP_Response.Data;
      User     : Stabbypossum_Storage.User;
      Config   : Stabbypossum_Server_Config.Server_Config);

   procedure Clear_UI_Session
     (Request  : Stabbypossum_HTTP_Request.Data;
      Response : in out Stabbypossum_HTTP_Response.Data;
      Config   : Stabbypossum_Server_Config.Server_Config);

   function UI_Session_UID
     (Request           : Stabbypossum_HTTP_Request.Data;
      Config            : Stabbypossum_Server_Config.Server_Config;
      Require_UI_Header : Boolean := True) return String;

   function Unauthorized
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_Auth;
