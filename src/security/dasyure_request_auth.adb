with Dasyure_Legacy_Fields;
with Ada.Strings.Unbounded;

with Dasyure_HTTP_Fields;
with Dasyure_JSON;

with Dasyure_Auth;
with Dasyure_Authentication_Helpers;
with Dasyure_Federated_View;
with Dasyure_FS;
with Dasyure_JSON_Boundary;
with Dasyure_JSON_Helpers;
with Dasyure_OAuth;
with Dasyure_OAuth_Helpers;
with Dasyure_String_Helpers;

package body Dasyure_Request_Auth is
   use Ada.Strings.Unbounded;
   use type Dasyure_HTTP_Request.Authorization_Type;
   use type Dasyure_JSON.Value_Kind;


   function Token_Get
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Token  : out Dasyure_JSON.Value) return Boolean
   is
      use Dasyure_JSON;
      Root : constant String := To_String (Config.Basedir);
   begin
      Token := Dasyure_JSON.Create_Null;

      if not Dasyure_String_Helpers.Is_Hex_String (ID) then
         return False;
      end if;

      declare
         Path : constant String := Dasyure_OAuth.Token_Path (Config, ID);
      begin
         if not Dasyure_FS.Exists_Under (Root, Path) then
            return False;
         end if;

         declare
            Checked : Unbounded_String;
            Check : constant Dasyure_JSON_Helpers.JSON_Check_Result :=
              Dasyure_JSON_Boundary.Roundtrip_Payload
                (Dasyure_FS.Read_Text_File_Under (Root, Path),
                 "oauth-token",
                 Checked);
         begin
            if not Dasyure_JSON_Helpers.JSON_Accepted (Check) then
               return False;
            end if;

            Token := Dasyure_JSON.Read (To_String (Checked));
         end;

         if Dasyure_JSON.Kind (Token) = Dasyure_JSON.Object_Value then
            declare
               Client_ID : constant String := Dasyure_JSON.String_Field (Token, "client_id");
               Token_Touched : constant Boolean :=
                 Dasyure_FS.Touch_File_Under (Root, Path);
               App_Touched : constant Boolean :=
                 (if Client_ID = ""
                    or else not Dasyure_String_Helpers.Is_Hex_String
                      (Client_ID)
                  then True
                  else Dasyure_FS.Touch_File_Under
                    (Root, Dasyure_OAuth.App_Path (Config, Client_ID)));
               pragma Unreferenced (Token_Touched, App_Touched);
            begin
               null;
            end;

            return True;
         end if;
      end;

      return False;
   exception
      when others =>
         Token := Dasyure_JSON.Create_Null;
         return False;
   end Token_Get;

   --  A user known from a request is active for the federated view.
   function Touched (UID : String) return String is
   begin
      if Dasyure_Authentication_Helpers.Is_Authenticated (UID) then
         Dasyure_Federated_View.Touch (UID);
      end if;
      return UID;
   end Touched;

   function Bearer_Token_UID
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config) return String
   is
      Header : constant String :=
        Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "authorization");
      Prefix : constant String := "Bearer ";
      Token_ID : constant String :=
        (if Dasyure_String_Helpers.Starts_With (Header, Prefix)
         then Header (Header'First + Prefix'Length .. Header'Last)
         else "");
      Token : Dasyure_JSON.Value;
      User  : Dasyure_Storage.User;
   begin
      if Token_ID /= "" and then Token_Get (Config, Token_ID, Token) then
         declare
            UID : constant String := Dasyure_JSON.String_Field (Token, "uid");
         begin
            if Dasyure_Authentication_Helpers.Is_Authenticated (UID)
              and then Dasyure_Storage.Open_User (Config, UID, User)
            then
               Dasyure_Federated_View.Touch (UID);
               return UID;
            end if;
         end;
      end if;

      return "";
   end Bearer_Token_UID;

   function Scope_Refused
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      Reading : Boolean;
      Path    : String) return Boolean
   is
      Header : constant String :=
        Dasyure_HTTP_Fields.Get_Values
          (Dasyure_HTTP_Request.Header (Request), "authorization");
      Prefix : constant String := "Bearer ";
      Token : Dasyure_JSON.Value;
   begin
      if Bearer_Token_UID (Request, Config) = ""
        or else not Token_Get
          (Config, Header (Header'First + Prefix'Length .. Header'Last), Token)
      then
         return False;
      end if;
      --  A token issued before scopes were recorded keeps what it had.
      return not Dasyure_OAuth_Helpers.Scope_Permits
        (Dasyure_JSON.String_Field
           (Token, "scope", Dasyure_OAuth_Helpers.All_Scopes),
         Reading, Path);
   end Scope_Refused;

   function Existing_Credential_UID
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config) return String
   is
      Bearer_UID : constant String := Bearer_Token_UID (Request, Config);
   begin
      if Dasyure_Authentication_Helpers.Is_Authenticated (Bearer_UID) then
         return Bearer_UID;
      end if;

      return Touched (Dasyure_Auth.UI_Session_UID
        (Request, Config, Require_UI_Header => False));
   end Existing_Credential_UID;

   function Is_Private_UI_Request
     (Request : Dasyure_HTTP_Request.Data) return Boolean
   is
   begin
      return Dasyure_HTTP_Fields.Get_Values
        (Dasyure_HTTP_Request.Header (Request), "x-instance-ui") = "1"
        or else Dasyure_HTTP_Fields.Get_Values
          (Dasyure_HTTP_Request.Header (Request),
           Dasyure_Legacy_Fields.Legacy ("x-instance-ui")) = "1";
   end Is_Private_UI_Request;

   function Authenticated_UID
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config) return String
   is
      Bearer_UID : constant String := Bearer_Token_UID (Request, Config);
      User : Dasyure_Storage.User;
   begin
      if Dasyure_Authentication_Helpers.Is_Authenticated (Bearer_UID) then
         return Bearer_UID;
      end if;

      if Is_Private_UI_Request (Request)
        and then Dasyure_HTTP_Request.Authorization_Mode (Request) = Dasyure_HTTP_Request.Basic
      then
         declare
            UID : constant String := Dasyure_HTTP_Request.Authorization_Name (Request);
         begin
            if Dasyure_Authentication_Helpers.Is_Authenticated (UID)
              and then Dasyure_Storage.Open_User (Config, UID, User)
              and then Dasyure_Auth.Login (Request, User, Config)
            then
               Dasyure_Federated_View.Touch (UID);
               return UID;
            end if;
         end;
      end if;

      return Touched (Dasyure_Auth.UI_Session_UID (Request, Config));
   end Authenticated_UID;

   function Cross_Site_Request
     (Request : Dasyure_HTTP_Request.Data) return Boolean
   is
      Site : constant String :=
        Dasyure_HTTP_Request.Header (Request, "Sec-Fetch-Site");
   begin
      return Site = "cross-site" or else Site = "same-site";
   end Cross_Site_Request;

   function Web_UI_Authorized
     (Request           : Dasyure_HTTP_Request.Data;
      User              : Dasyure_Storage.User;
      Config            : Dasyure_Server_Config.Server_Config;
      Require_UI_Header : Boolean := False) return Boolean
   is
      Authorized : constant Boolean :=
        Dasyure_Authentication_Helpers.Web_UI_Authorized
          (Basic_OK    => Dasyure_Auth.Login (Request, User, Config),
           Session_UID =>
             Dasyure_Auth.UI_Session_UID
               (Request, Config, Require_UI_Header => Require_UI_Header),
           Target_UID  => To_String (User.UID));
   begin
      if Authorized then
         Dasyure_Federated_View.Touch (To_String (User.UID));
      end if;
      return Authorized;
   end Web_UI_Authorized;
end Dasyure_Request_Auth;
