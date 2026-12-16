with Dasyure_HTTP_Response;
with Dasyure_HTTP_Request;

with Dasyure_Server_Config;
with Dasyure_Storage;

package Dasyure_Auth is
   function Check_Password
     (Config   : Dasyure_Server_Config.Server_Config;
      UID      : String;
      Password : String;
      Hash     : String;
      Cookie   : String) return Boolean;

   function Login
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config) return Boolean;

   procedure Set_UI_Session
     (Response : in out Dasyure_HTTP_Response.Data;
      User     : Dasyure_Storage.User;
      Config   : Dasyure_Server_Config.Server_Config);

   procedure Clear_UI_Session
     (Request  : Dasyure_HTTP_Request.Data;
      Response : in out Dasyure_HTTP_Response.Data;
      Config   : Dasyure_Server_Config.Server_Config);

   function UI_Session_UID
     (Request           : Dasyure_HTTP_Request.Data;
      Config            : Dasyure_Server_Config.Server_Config;
      Require_UI_Header : Boolean := True) return String;

   function Unauthorized
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;
end Dasyure_Auth;
