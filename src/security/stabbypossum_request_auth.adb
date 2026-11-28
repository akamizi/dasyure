with Stabbypossum_Legacy_Fields;
with Ada.Strings.Unbounded;

with Stabbypossum_HTTP_Fields;
with Stabbypossum_JSON;

with Stabbypossum_Auth;
with Stabbypossum_Authentication_Helpers;
with Stabbypossum_Federated_View;
with Stabbypossum_FS;
with Stabbypossum_JSON_Boundary;
with Stabbypossum_JSON_Helpers;
with Stabbypossum_OAuth;
with Stabbypossum_String_Helpers;

package body Stabbypossum_Request_Auth is
   use Ada.Strings.Unbounded;
   use type Stabbypossum_HTTP_Request.Authorization_Type;
   use type Stabbypossum_JSON.Value_Kind;


   function Token_Get
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Token  : out Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_JSON;
      Root : constant String := To_String (Config.Basedir);
   begin
      Token := Stabbypossum_JSON.Create_Null;

      if not Stabbypossum_String_Helpers.Is_Hex_String (ID) then
         return False;
      end if;

      declare
         Path : constant String := Stabbypossum_OAuth.Token_Path (Config, ID);
      begin
         if not Stabbypossum_FS.Exists_Under (Root, Path) then
            return False;
         end if;

         declare
            Checked : Unbounded_String;
            Check : constant Stabbypossum_JSON_Helpers.JSON_Check_Result :=
              Stabbypossum_JSON_Boundary.Roundtrip_Payload
                (Stabbypossum_FS.Read_Text_File_Under (Root, Path),
                 "oauth-token",
                 Checked);
         begin
            if not Stabbypossum_JSON_Helpers.JSON_Accepted (Check) then
               return False;
            end if;

            Token := Stabbypossum_JSON.Read (To_String (Checked));
         end;

         if Stabbypossum_JSON.Kind (Token) = Stabbypossum_JSON.Object_Value then
            declare
               Client_ID : constant String := Stabbypossum_JSON.String_Field (Token, "client_id");
               Token_Touched : constant Boolean :=
                 Stabbypossum_FS.Touch_File_Under (Root, Path);
               App_Touched : constant Boolean :=
                 (if Client_ID = ""
                    or else not Stabbypossum_String_Helpers.Is_Hex_String
                      (Client_ID)
                  then True
                  else Stabbypossum_FS.Touch_File_Under
                    (Root, Stabbypossum_OAuth.App_Path (Config, Client_ID)));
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
         Token := Stabbypossum_JSON.Create_Null;
         return False;
   end Token_Get;

   --  A user known from a request is active for the federated view.
   function Touched (UID : String) return String is
   begin
      if Stabbypossum_Authentication_Helpers.Is_Authenticated (UID) then
         Stabbypossum_Federated_View.Touch (UID);
      end if;
      return UID;
   end Touched;

   function Bearer_Token_UID
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config) return String
   is
      Header : constant String :=
        Stabbypossum_HTTP_Fields.Get_Values (Stabbypossum_HTTP_Request.Header (Request), "authorization");
      Prefix : constant String := "Bearer ";
      Token_ID : constant String :=
        (if Stabbypossum_String_Helpers.Starts_With (Header, Prefix)
         then Header (Header'First + Prefix'Length .. Header'Last)
         else "");
      Token : Stabbypossum_JSON.Value;
      User  : Stabbypossum_Storage.User;
   begin
      if Token_ID /= "" and then Token_Get (Config, Token_ID, Token) then
         declare
            UID : constant String := Stabbypossum_JSON.String_Field (Token, "uid");
         begin
            if Stabbypossum_Authentication_Helpers.Is_Authenticated (UID)
              and then Stabbypossum_Storage.Open_User (Config, UID, User)
            then
               Stabbypossum_Federated_View.Touch (UID);
               return UID;
            end if;
         end;
      end if;

      return "";
   end Bearer_Token_UID;

   function Existing_Credential_UID
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config) return String
   is
      Bearer_UID : constant String := Bearer_Token_UID (Request, Config);
   begin
      if Stabbypossum_Authentication_Helpers.Is_Authenticated (Bearer_UID) then
         return Bearer_UID;
      end if;

      return Touched (Stabbypossum_Auth.UI_Session_UID
        (Request, Config, Require_UI_Header => False));
   end Existing_Credential_UID;

   function Is_Private_UI_Request
     (Request : Stabbypossum_HTTP_Request.Data) return Boolean
   is
   begin
      return Stabbypossum_HTTP_Fields.Get_Values
        (Stabbypossum_HTTP_Request.Header (Request), "x-instance-ui") = "1"
        or else Stabbypossum_HTTP_Fields.Get_Values
          (Stabbypossum_HTTP_Request.Header (Request),
           Stabbypossum_Legacy_Fields.Legacy ("x-instance-ui")) = "1";
   end Is_Private_UI_Request;

   function Authenticated_UID
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config) return String
   is
      Bearer_UID : constant String := Bearer_Token_UID (Request, Config);
      User : Stabbypossum_Storage.User;
   begin
      if Stabbypossum_Authentication_Helpers.Is_Authenticated (Bearer_UID) then
         return Bearer_UID;
      end if;

      if Is_Private_UI_Request (Request)
        and then Stabbypossum_HTTP_Request.Authorization_Mode (Request) = Stabbypossum_HTTP_Request.Basic
      then
         declare
            UID : constant String := Stabbypossum_HTTP_Request.Authorization_Name (Request);
         begin
            if Stabbypossum_Authentication_Helpers.Is_Authenticated (UID)
              and then Stabbypossum_Storage.Open_User (Config, UID, User)
              and then Stabbypossum_Auth.Login (Request, User, Config)
            then
               Stabbypossum_Federated_View.Touch (UID);
               return UID;
            end if;
         end;
      end if;

      return Touched (Stabbypossum_Auth.UI_Session_UID (Request, Config));
   end Authenticated_UID;

   function Cross_Site_Request
     (Request : Stabbypossum_HTTP_Request.Data) return Boolean
   is
      Site : constant String :=
        Stabbypossum_HTTP_Request.Header (Request, "Sec-Fetch-Site");
   begin
      return Site = "cross-site" or else Site = "same-site";
   end Cross_Site_Request;

   function Web_UI_Authorized
     (Request           : Stabbypossum_HTTP_Request.Data;
      User              : Stabbypossum_Storage.User;
      Config            : Stabbypossum_Server_Config.Server_Config;
      Require_UI_Header : Boolean := False) return Boolean
   is
      Authorized : constant Boolean :=
        Stabbypossum_Authentication_Helpers.Web_UI_Authorized
          (Basic_OK    => Stabbypossum_Auth.Login (Request, User, Config),
           Session_UID =>
             Stabbypossum_Auth.UI_Session_UID
               (Request, Config, Require_UI_Header => Require_UI_Header),
           Target_UID  => To_String (User.UID));
   begin
      if Authorized then
         Stabbypossum_Federated_View.Touch (To_String (User.UID));
      end if;
      return Authorized;
   end Web_UI_Authorized;
end Stabbypossum_Request_Auth;
