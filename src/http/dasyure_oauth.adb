with Ada.Calendar;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with Dasyure_HTTP_Messages;
with Dasyure_Legacy_Names;

with Dasyure_Auth;
with Dasyure_Escaping_Helpers;
with Dasyure_FS;
with Dasyure_HTTP_Helpers;
with Dasyure_HTTP_In_Boundary;
with Dasyure_JSON_Helpers;
with Dasyure_Log;
with Dasyure_OAuth_Helpers;
with Dasyure_Password_Hash_Helpers;
with Dasyure_Rate_Limit;
with Dasyure_Session_Helpers;
with Dasyure_Storage;
with Dasyure_UI;
with Dasyure_String_Helpers;
with Dasyure_Token_Naming_Helpers;
with Dasyure_Unpredictable_Token;
with Dasyure_Version;

package body Dasyure_OAuth is
   use Ada.Strings.Unbounded;
   use Dasyure_OAuth_Helpers;
   use type Ada.Calendar.Time;
   use type Dasyure_HTTP_Request.Authorization_Type;
   use type Dasyure_JSON.Value_Kind;


   function HTML_Bad_Request return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S400,
         "<h1>400 Bad Request (dasyure)</h1>",
         "text/html; charset=utf-8");
   end HTML_Bad_Request;

   function HTML_Forbidden return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S403,
         "<h1>403 Forbidden (dasyure)</h1>",
         "text/html; charset=utf-8");
   end HTML_Forbidden;

   function HTML_Unauthorized return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Build
        ("text/html; charset=utf-8", "", Dasyure_HTTP_Messages.S401);
   end HTML_Unauthorized;

   function Strip_Query (URI : String) return String is
      Pos : constant Natural := Ada.Strings.Fixed.Index (URI, "?");
   begin
      if Pos = 0 then
         return URI;
      end if;

      return URI (URI'First .. Pos - 1);
   end Strip_Query;

   function JSON_String (Value : String) return String is
   begin
      return Dasyure_JSON_Helpers.JSON_String (Value);
   end JSON_String;

   function HTML_String (Value : String) return String is
   begin
      return Dasyure_Escaping_Helpers.OAuth_HTML_String (Value);
   end HTML_String;

   function String_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "") return String
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Object, Name)
        and then Dasyure_JSON.Kind (Dasyure_JSON.Get (Object, Name))
          = Dasyure_JSON.String_Value
      then
         return String'(Dasyure_JSON.Get (Object, Name));
      end if;

      return Default;
   end String_Field;

   -- Routes the stored/submitted client_secret comparison through the
   -- same constant-time helper the login password and guard-cookie
   -- signature checks already use, closing the same byte-at-a-time
   -- timing side-channel for OAuth client authentication. A submitted
   -- value longer than Constant_Time_Equal's bound (form bodies can run
   -- to hundreds of KB, well past that) can never equal an
   -- internally-generated secret, so it is rejected up front without
   -- calling into the helper -- Constant_Time_Equal's own precondition
   -- caps both operands, and this keeps that cap from ever being
   -- violated by attacker-controlled input.
   function Client_Secret_Matches (Stored, Submitted : String) return Boolean
   is
   begin
      return Stored'Length <= Dasyure_Password_Hash_Helpers.Max_Part_Length
        and then Submitted'Length
          <= Dasyure_Password_Hash_Helpers.Max_Part_Length
        and then Dasyure_Password_Hash_Helpers.Constant_Time_Equal
          (Stored, Submitted);
   end Client_Secret_Matches;

   function Integer_Image (Value : Long_Long_Integer) return String is
   begin
      return Ada.Strings.Fixed.Trim
        (Long_Long_Integer'Image (Value), Ada.Strings.Both);
   end Integer_Image;

   function Random_String (Salt : String := "") return String is
      pragma Unreferenced (Salt);
   begin
      return Dasyure_Unpredictable_Token.Random_Hex (32);
   end Random_String;

   function Unix_Seconds return Long_Long_Integer is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
   begin
      return Long_Long_Integer (Ada.Calendar.Clock - Epoch);
   end Unix_Seconds;

   function Read_File (Path : String) return String is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Dasyure_FS.Read_Text_File_Under (Root, Path);
   end Read_File;

   function Write_File (Path, Data : String) return Boolean is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Dasyure_FS.Write_Text_File_Under (Root, Path, Data);
   end Write_File;

   function App_Path
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return String
   is
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (Config.Basedir), "app"),
         ID & ".json");
   end App_Path;

   function App_Get
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      App    : out Dasyure_JSON.Value) return Boolean
   is
      use Dasyure_JSON;
   begin
      App := Dasyure_JSON.Create_Null;

      if not Dasyure_String_Helpers.Is_Hex_String (ID) then
         return False;
      end if;

      declare
         Path : constant String := App_Path (Config, ID);
      begin
         if not Dasyure_FS.Exists (Path) then
            return False;
         end if;

         App := Read (Read_File (Path));
         return Dasyure_JSON.Kind (App) = Dasyure_JSON.Object_Value;
      end;
   exception
      when others =>
         App := Dasyure_JSON.Create_Null;
         return False;
   end App_Get;

   function App_Save
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      App    : Dasyure_JSON.Value) return Boolean
   is
   begin
      if not Dasyure_String_Helpers.Is_Hex_String (ID) then
         return False;
      end if;

      return Write_File
        (App_Path (Config, ID), Dasyure_JSON.Write (App));
   end App_Save;

   function App_Delete
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
   begin
      if not Dasyure_String_Helpers.Is_Hex_String (ID) then
         return False;
      end if;

      declare
         Path : constant String := App_Path (Config, ID);
         Deleted : constant Boolean :=
           Dasyure_FS.Delete_File_Under
             (Ada.Directories.Containing_Directory (Path), Path);
      begin
         pragma Unreferenced (Deleted);
      end;

      return True;
   exception
      when others =>
         return False;
   end App_Delete;

   --  What an app registered for; everything, when it predates the record.
   function App_Scopes (App : Dasyure_JSON.Value) return String is
     (String_Field (App, "scope", All_Scopes));

   --  Codes waiting to be exchanged are kept in the app's record, each
   --  with the user and scopes it was issued for: ten minutes, and no
   --  more than the newest sixteen.
   Code_Lifetime : constant := 600;
   Max_Pending_Codes : constant := 16;

   function Is_Pending (Item : Dasyure_JSON.Value) return Boolean is
     (Unix_Seconds - Long_Long_Integer (Dasyure_JSON.Natural_Field (Item, "at"))
        <= Code_Lifetime);

   function Pending_Code
     (App  : Dasyure_JSON.Value;
      Code : String;
      Item : out Dasyure_JSON.Value) return Boolean
   is
      Codes : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Array_Field (App, "codes");
   begin
      for Index in 1 .. Dasyure_JSON.Length (Codes) loop
         Item := Dasyure_JSON.Element (Codes, Index);
         if Is_Pending (Item)
           and then Authorization_Code_Valid
             (String_Field (Item, "code"), Code)
         then
            return True;
         end if;
      end loop;
      Item := Dasyure_JSON.Create_Null;
      return False;
   end Pending_Code;

   --  Keeps the codes still good, leaving out Spent.
   procedure Drop_Pending_Code
     (App   : in out Dasyure_JSON.Value;
      Spent : String)
   is
      Codes : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Array_Field (App, "codes");
      Count : constant Natural := Dasyure_JSON.Length (Codes);
      Kept : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
   begin
      for Index in 1 .. Count loop
         declare
            Item : constant Dasyure_JSON.Value :=
              Dasyure_JSON.Element (Codes, Index);
         begin
            if Is_Pending (Item)
              and then Index + Max_Pending_Codes > Count
              and then String_Field (Item, "code") /= Spent
            then
               Dasyure_JSON.Append (Kept, Item);
            end if;
         end;
      end loop;
      Dasyure_JSON.Set_Field (App, "codes", Kept);
   end Drop_Pending_Code;

   procedure Add_Pending_Code
     (App   : in out Dasyure_JSON.Value;
      Code  : String;
      UID   : String;
      Scope : String)
   is
      Item : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
      Codes : Dasyure_JSON.Value;
   begin
      Dasyure_JSON.Set_Field (Item, "code", Code);
      Dasyure_JSON.Set_Field (Item, "uid", UID);
      Dasyure_JSON.Set_Field (Item, "scope", Scope);
      Dasyure_JSON.Set_Field (Item, "at", Integer (Unix_Seconds));
      Drop_Pending_Code (App, "");
      Codes := Dasyure_JSON.Array_Field (App, "codes");
      Dasyure_JSON.Append (Codes, Item);
      Dasyure_JSON.Set_Field (App, "codes", Codes);
   end Add_Pending_Code;

   function Token_Path
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return String
   is
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose
           (To_String (Config.Basedir),
            Dasyure_Token_Naming_Helpers.Token_Directory_Name),
         Dasyure_Token_Naming_Helpers.Token_File_Name (ID));
   end Token_Path;

   function Store_Token
     (Config        : Dasyure_Server_Config.Server_Config;
      Token         : String;
      Client_ID     : String;
      Client_Secret : String;
      UID           : String;
      Code          : String;
      Scope         : String) return Boolean
   is
      Payload : constant String :=
        "{""token"":"
        & JSON_String (Token)
        & ",""client_id"":"
        & JSON_String (Client_ID)
        & ",""client_secret"":"
        & JSON_String (Client_Secret)
        & ",""uid"":"
        & JSON_String (UID)
        & ",""code"":"
        & JSON_String (Code)
        & ",""scope"":"
        & JSON_String (Scope)
        & "}";
   begin
      return Write_File (Token_Path (Config, Token), Payload);
   end Store_Token;

   function Token_Get
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Token  : out Dasyure_JSON.Value) return Boolean
   is
      use Dasyure_JSON;
   begin
      Token := Dasyure_JSON.Create_Null;

      if not Dasyure_String_Helpers.Is_Hex_String (ID) then
         return False;
      end if;

      declare
         Path : constant String := Token_Path (Config, ID);
      begin
         if not Dasyure_FS.Exists (Path) then
            return False;
         end if;

         Token := Read (Read_File (Path));
         return Dasyure_JSON.Kind (Token) = Dasyure_JSON.Object_Value;
      end;
   exception
      when others =>
         Token := Dasyure_JSON.Create_Null;
         return False;
   end Token_Get;

   function Token_Delete
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
   begin
      if not Dasyure_String_Helpers.Is_Hex_String (ID) then
         return False;
      end if;

      declare
         Path : constant String := Token_Path (Config, ID);
         Deleted : constant Boolean :=
           Dasyure_FS.Delete_File_Under
             (Ada.Directories.Containing_Directory (Path), Path);
      begin
         pragma Unreferenced (Deleted);
      end;

      return True;
   exception
      when others =>
         return False;
   end Token_Delete;

   function Post_Parameter
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      JSON    : Dasyure_JSON.Value;
      Name    : String) return String
   is
   begin
      return
        Dasyure_HTTP_In_Boundary.Post_Parameter
          (Request,
           Payload,
           JSON,
           Name,
           Fallback_Request_For_Form => False);
   end Post_Parameter;

   function Password_Hash_Diagnostics (Hash : String) return String is
      Colon : constant Natural := Ada.Strings.Fixed.Index (Hash, ":");
      Nonce_Bytes : Natural := 0;
      Digest_Bytes : Natural := 0;
      Format : Unbounded_String := To_Unbounded_String ("missing-colon");
   begin
      if Colon /= 0 then
         Nonce_Bytes := Colon - Hash'First;
         Digest_Bytes := Hash'Last - Colon;

         if Colon = Hash'First or else Colon = Hash'Last then
            Format := To_Unbounded_String ("malformed-colon");
         elsif Nonce_Bytes = 8
           and then Digest_Bytes = 40
           and then Dasyure_String_Helpers.Is_Hex_String
             (Hash (Hash'First .. Colon - 1))
           and then Dasyure_String_Helpers.Is_Hex_String
             (Hash (Colon + 1 .. Hash'Last))
         then
            Format := To_Unbounded_String ("nonce-sha1");
         else
            Format := To_Unbounded_String ("unknown");
         end if;
      end if;

      return Dasyure_Log.Field ("hash-format", To_String (Format))
        & Dasyure_Log.Field ("hash-bytes", Hash'Length)
        & Dasyure_Log.Field ("hash-colon", Colon)
        & Dasyure_Log.Field ("nonce-bytes", Nonce_Bytes)
        & Dasyure_Log.Field ("digest-bytes", Digest_Bytes);
   end Password_Hash_Diagnostics;

   function OAuth_Credential_Diagnostics
     (Raw_Login : String;
      Login     : String;
      Password  : String) return String is
   begin
      return Dasyure_Log.Field
          ("login", (if Login = "" then "(empty)" else "(present)"))
        & Dasyure_Log.Field ("login-mask", Dasyure_Log.Masked (Login))
        & Dasyure_Log.Field
          ("raw-login-mask", Dasyure_Log.Masked (Raw_Login))
        & Dasyure_Log.Field
          ("passwd-mask", Dasyure_Log.Masked (Password));
   end OAuth_Credential_Diagnostics;

   function OAuth_Login_Page
     (Config : Dasyure_Server_Config.Server_Config;
      Error  : String;
      Action : String;
      Redir  : String;
      CID    : String;
      State  : String;
      Nonce  : String;
      Scope  : String := "") return String
   is
      Host  : constant String := HTML_String (To_String (Config.Host));
      Proto : constant String := HTML_String (To_String (Config.Protocol));
   begin
      return "<!DOCTYPE html>" & ASCII.LF
        & "<html>" & ASCII.LF
        & "<head>" & ASCII.LF
        & "<title>" & Host & " OAuth - Snac2</title>" & ASCII.LF
        & "<meta content=""width=device-width, initial-scale=1,"
        & " minimum-scale=1, user-scalable=no"" name=""viewport"">"
        & "<link rel=""stylesheet"" href=""/static/semantic-ui/"
        & "semantic.journal.min.css"">" & ASCII.LF
        & "<style>"
        & ":root{color-scheme:light}"
        & "body.xeno-oauth{min-height:100vh;margin:0;display:flex;"
        & "align-items:center;justify-content:center;background:#f7f7f8;"
        & "padding:1.25rem}"
        & ".xeno-oauth-box{width:min(100%,28rem)}"
        & ".xeno-oauth-title{text-align:center;margin-bottom:1.5rem}"
        & ".xeno-oauth-form{background:#fff;border:1px solid rgba(34,36,38,.15);"
        & "border-radius:6px;padding:1.5rem;box-shadow:0 1px 2px rgba(0,0,0,.04)}"
        & ".xeno-oauth-form label{color:#222!important}"
        & ".xeno-oauth-form input[type=text],.xeno-oauth-form input[type=password]"
        & "{background:#fff!important;color:#111!important;"
        & "caret-color:#111!important;border-color:#c7c9d1!important}"
        & ".xeno-oauth-error:empty{display:none}"
        & ".xeno-oauth-submit{min-height:3.25rem;font-size:1.15rem!important}"
        & ".xeno-oauth-version{text-align:center;color:#666;margin-top:1rem}"
        & "@media(max-width:480px){body.xeno-oauth{align-items:flex-start;"
        & "padding:1rem;padding-top:12vh}.xeno-oauth-form{padding:1rem}"
        & ".xeno-oauth-submit{width:100%}}"
        & "</style>" & ASCII.LF
        & Dasyure_UI.PWA_Head & ASCII.LF
        & "</head>" & ASCII.LF
        & "<body class=""xeno-oauth""><main class=""xeno-oauth-box"">"
        & "<h1 class=""ui header xeno-oauth-title"">"
        & Host
        & " OAuth identify</h1>" & ASCII.LF
        & "<div class=""ui negative message xeno-oauth-error"">"
        & HTML_String (Error)
        & "</div>" & ASCII.LF
        & "<form method=""post"" enctype=""application/x-www-form-urlencoded"""
        & " class=""ui form xeno-oauth-form"""
        & " accept-charset=""UTF-8"" autocomplete=""off"" action="""
        & Proto
        & "://"
        & Host
        & "/"
        & HTML_String (Action)
        & """>" & ASCII.LF
        & "<div class=""field""><label>Login</label>"
        & "<input type=""text"" name=""login"""
        & " autocomplete=""username"" autocapitalize=""none"""
        & " autocorrect=""off"" spellcheck=""false""></div>" & ASCII.LF
        & "<div class=""field""><label>Password</label>"
        & "<input type=""password"" name=""passwd"" value="""""
        & " autocomplete=""off"" autocapitalize=""none"""
        & " autocorrect=""off"" spellcheck=""false""></div>" & ASCII.LF
        & "<input type=""hidden"" name=""redir"" value="""
        & HTML_String (Redir)
        & """>" & ASCII.LF
        & "<input type=""hidden"" name=""cid"" value="""
        & HTML_String (CID)
        & """>" & ASCII.LF
        & "<input type=""hidden"" name=""state"" value="""
        & HTML_String (State)
        & """>" & ASCII.LF
        & "<input type=""hidden"" name=""scope"" value="""
        & HTML_String (Scope)
        & """>" & ASCII.LF
        & "<input type=""hidden"" name=""xeno_ui_nonce"" value="""
        & HTML_String (Nonce)
        & """>" & ASCII.LF
        & "<button class=""ui primary fluid button xeno-oauth-submit"""
        & " type=""submit"">OK</button>" & ASCII.LF
        & "</form><p class=""xeno-oauth-version"">"
        & HTML_String (Dasyure_Version.Runtime_Product_Token)
        & "</p></main></body></html>" & ASCII.LF;
   end OAuth_Login_Page;

   --  The login form posts here and the browser follows the 303 to the
   --  app's redirect_uri, which CSP form-action checks too: the page names
   --  it, when Redirect_URI is the one CID registered.
   function With_Form_Source
     (Response     : Dasyure_HTTP_Response.Data;
      Config       : Dasyure_Server_Config.Server_Config;
      CID          : String;
      Redirect_URI : String) return Dasyure_HTTP_Response.Data
   is
      Result : Dasyure_HTTP_Response.Data := Response;
      App    : Dasyure_JSON.Value;
   begin
      if App_Get (Config, CID, App)
        and then Dasyure_OAuth_Helpers.Redirect_URI_Matches
          (String_Field (App, "redirect_uri"), Redirect_URI)
      then
         Dasyure_HTTP_Response.Update_Header
           (Result,
            "Content-Security-Policy",
            Dasyure_HTTP_Helpers.Public_Content_Security_Policy
              (Dasyure_OAuth_Helpers.OAuth_Redirect_Form_Source
                 (Redirect_URI)));
      end if;
      return Result;
   end With_Form_Source;

   function Primed_With_Guard_Cookie
     (Response : Dasyure_HTTP_Response.Data;
      Request  : Dasyure_HTTP_Request.Data;
      Config   : Dasyure_Server_Config.Server_Config) return Dasyure_HTTP_Response.Data
   is
      -- Every login-submission endpoint gated by Dasyure_Auth.
      -- Check_Password now requires a verified guard cookie before it
      -- will compare a password at all, so the page that renders each
      -- login form (called from here, GET) must hand the browser one up
      -- front -- otherwise a normal first-time visitor's very first POST
      -- would always be rejected with no way to obtain a cookie except
      -- an out-of-context redirect that discards this OAuth flow's
      -- client_id/redirect_uri/state. Mirrors Admin_Login_Redirect's
      -- priming, just at the GET that shows the form rather than after a
      -- failed POST.
      Result : Dasyure_HTTP_Response.Data := Response;
   begin
      if Dasyure_Rate_Limit.Guard_Cookie_Value (Request) = "" then
         Dasyure_Rate_Limit.Set_Guard_Cookie (Result, Config);
      end if;
      return Result;
   end Primed_With_Guard_Cookie;

   function Handle_Get
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      URI : constant String := Strip_Query (Dasyure_HTTP_Request.URI (Request));
   begin
      if URI = "/oauth/authorize" then
         declare
            Client_ID     : constant String :=
              Dasyure_HTTP_Request.Parameter (Request, "client_id");
            Redirect_URI  : constant String :=
              Dasyure_HTTP_Request.Parameter (Request, "redirect_uri");
            Response_Type : constant String :=
              Dasyure_HTTP_Request.Parameter (Request, "response_type");
            State         : constant String :=
              Dasyure_HTTP_Request.Parameter (Request, "state");
            Scope         : constant String :=
              Dasyure_HTTP_Request.Parameter (Request, "scope");
            UI_Nonce      : constant String := Random_String ("oauth-ui-nonce");
            App           : Dasyure_JSON.Value;
         begin
            if not OAuth_Authorize_Arguments_OK
                 (Client_ID, Redirect_URI, Response_Type)
              or else not App_Get (Config, Client_ID, App)
              or else not Dasyure_OAuth_Helpers.Redirect_URI_Matches
                (String_Field (App, "redirect_uri"), Redirect_URI)
            then
               Dasyure_Log.Info_XULF
                 (Context => "oauth.authorize",
                  Event   => "reject",
                  Reason  => "redirect-uri-mismatch-or-bad-args",
                  File    => "src/http/dasyure_oauth.adb",
                  Line    => 454,
                  Site    => "xulf-3d8a6f2c-1b7e-4c9a-9f3d-6e2b8a4c7d15",
                  Extra   =>
                    Dasyure_Log.Field ("cid-bytes", Client_ID'Length)
                    & Dasyure_Log.Field ("redir-bytes", Redirect_URI'Length)
                    & Dasyure_Log.Field ("response-type", Response_Type)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "cid-bytes,redir-bytes,response-type,retry");
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S400, "" & ASCII.LF, "text/html");
            end if;

            Dasyure_JSON.Set_Field (App, "ui_nonce", UI_Nonce);
            if not App_Save (Config, Client_ID, App) then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "text/html");
            end if;

            Dasyure_Log.Debug_XULF
              (Context => "oauth.authorize",
               Event   => "issued",
               Reason  => "authorization-page-issued",
               File    => "src/http/dasyure_oauth.adb",
               Line    => 500,
               Site    => "xulf-775573b6-f17c-4cc8-a30d-013e1723aba7",
               Extra   =>
                 Dasyure_Log.Field ("cid-bytes", Client_ID'Length)
                 & Dasyure_Log.Field
                   ("redir-bytes", Redirect_URI'Length)
                 & Dasyure_Log.Field
                   ("state-bytes", State'Length)
                 & Dasyure_Log.Field
                   ("nonce-bytes", UI_Nonce'Length),
               Required_Fields =>
                 "cid-bytes,redir-bytes,state-bytes,nonce-bytes");

            return Primed_With_Guard_Cookie
              (With_Form_Source
                 (Dasyure_HTTP_Response.Build
                    ("text/html",
                     OAuth_Login_Page
                       (Config,
                        "",
                        "oauth/x-snac-login",
                        Redirect_URI,
                        Client_ID,
                        State,
                        UI_Nonce,
                        Scope)),
                  Config, Client_ID, Redirect_URI),
               Request, Config);
         end;
      elsif URI = "/oauth/x-snac-get-token" then
         return Primed_With_Guard_Cookie
           (Dasyure_HTTP_Response.Build
              ("text/html",
               OAuth_Login_Page
                 (Config, "", "oauth/x-snac-get-token", "", "", "", "")),
            Request, Config);
      elsif URI = "/oauth/dasyure-ui-login"
        or else URI = Dasyure_Legacy_Names.Previous_Login_Path
      then
         return Primed_With_Guard_Cookie
           (Dasyure_HTTP_Response.Build
              ("text/html",
               OAuth_Login_Page
                 (Config, "", "oauth/dasyure-ui-login", "", "", "", "")),
            Request, Config);
      end if;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "text/html");
   end Handle_Get;

   function Login_Post
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Data    : Dasyure_JSON.Value;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Raw_Login : constant String :=
        Post_Parameter (Request, Payload, Data, "login");
      Login    : constant String :=
        OAuth_Canonical_Login
          (Raw_Login, To_String (Config.Host));
      Password : constant String :=
        Post_Parameter (Request, Payload, Data, "passwd");
      Redir    : constant String :=
        Post_Parameter (Request, Payload, Data, "redir");
      CID      : constant String :=
        Post_Parameter (Request, Payload, Data, "cid");
      State    : constant String :=
        Post_Parameter (Request, Payload, Data, "state");
      Nonce    : constant String :=
        Post_Parameter (Request, Payload, Data, "xeno_ui_nonce");
      Asked_Scope : constant String :=
        Post_Parameter (Request, Payload, Data, "scope");
      Default_Body : constant String :=
        OAuth_Login_Page
          (Config,
           "LOGIN INCORRECT",
           "oauth/x-snac-login",
           Redir,
           CID,
           State,
           Nonce,
           Asked_Scope);

      function Failure (Reason : String) return Dasyure_HTTP_Response.Data is
      begin
         Dasyure_Log.Debug_XULF
           (Context => "oauth.login",
            Event   => "failed",
            Reason  => Reason,
            File    => "src/http/dasyure_oauth.adb",
            Line    => 574,
            Site    => "xulf-c056c654-94a0-4a3e-8852-5f1ce4146928",
            Extra   =>
              OAuth_Credential_Diagnostics (Raw_Login, Login, Password)
              & Dasyure_Log.Field
                ("payload-bytes", Payload'Length)
              & Dasyure_Log.Field
                ("raw-login-bytes", Raw_Login'Length)
              & Dasyure_Log.Field
                ("login-bytes", Login'Length)
              & Dasyure_Log.Field
                ("passwd-bytes", Password'Length)
              & Dasyure_Log.Field
                ("redir-bytes", Redir'Length)
              & Dasyure_Log.Field
                ("cid-bytes", CID'Length)
              & Dasyure_Log.Field
                ("state-bytes", State'Length)
              & Dasyure_Log.Field
                ("nonce-bytes", Nonce'Length)
              & Dasyure_Log.Field
                ("passwd-present", Boolean'Image (Password /= ""))
              & Dasyure_Log.Field
                ("redir-present", Boolean'Image (Redir /= ""))
              & Dasyure_Log.Field
                ("cid-present", Boolean'Image (CID /= ""))
              & Dasyure_Log.Field
                ("nonce-present", Boolean'Image (Nonce /= "")),
            Required_Fields =>
              "login,login-mask,raw-login-mask,passwd-mask,"
              & "payload-bytes,raw-login-bytes,login-bytes,"
              & "passwd-bytes,redir-bytes,cid-bytes,state-bytes,"
              & "nonce-bytes,passwd-present,redir-present,"
              & "cid-present,nonce-present");

         return With_Form_Source
           (Dasyure_HTTP_Response.Build ("text/html", Default_Body),
            Config, CID, Redir);
      end Failure;
   begin
      if not OAuth_Login_Arguments_OK (Login, Password, Redir, CID) then
         return Failure ("arguments");
      end if;

      declare
         User : Dasyure_Storage.User;
         App  : Dasyure_JSON.Value;
      begin
         if not App_Get (Config, CID, App) then
            return Failure ("app");
         end if;

         -- The redirect target actually used to deliver the authorization
         -- code is this POST's own "redir" field, not whatever was
         -- validated when /oauth/authorize rendered the login page --
         -- nothing stops a request straight to this endpoint with a
         -- different "redir". Re-validate here, at the point the redirect
         -- actually happens, against the app's registered redirect_uri.
         if not Dasyure_OAuth_Helpers.Redirect_URI_Matches
           (String_Field (App, "redirect_uri"), Redir)
         then
            Dasyure_Log.Info_XULF
              (Context => "oauth.login",
               Event   => "reject",
               Reason  => "redirect-uri-mismatch",
               File    => "src/http/dasyure_oauth.adb",
               Line    => 601,
               Site    => "xulf-8e3d6a1c-4f7b-4c9e-8a2d-9c5e7b3f4a61",
               Extra   =>
                 Dasyure_Log.Field ("cid-bytes", CID'Length)
                 & Dasyure_Log.Field ("redir-bytes", Redir'Length),
               Required_Fields => "cid-bytes,redir-bytes");
            return Failure ("redirect-uri");
         end if;

         if not Dasyure_Storage.Open_User (Config, Login, User) then
            return Failure ("open-user");
         end if;
         --  Nobody logs into a feed account (doc/feed-actors.md).
         if User.Feed then
            return Failure ("feed-account");
         end if;

         declare
            Hash : constant String := To_String (User.Passwd_Hash);
            Cookie : constant String :=
              Dasyure_Rate_Limit.Guard_Cookie_Value (Request);
         begin
            if Cookie = "" then
               return Dasyure_Rate_Limit.Guard_Cookie_Priming_Redirect
                 ("/oauth/dasyure-ui-login", Config);
            end if;

            if not Dasyure_Auth.Check_Password
              (Config, To_String (User.UID), Password, Hash, Cookie)
            then
               Dasyure_Log.Debug_XULF
                 (Context => "oauth.login",
                  Event   => "password-check",
                  Reason  => "mismatch",
                  File    => "src/http/dasyure_oauth.adb",
                  Line    => 638,
                  Site    => "xulf-00c125e7-b16f-47a7-9e16-eb2b699aace1",
                  Extra   =>
                    OAuth_Credential_Diagnostics
                      (Raw_Login, Login, Password)
                    & Dasyure_Log.Field ("passwd-bytes", Password'Length)
                    & Dasyure_Log.Field
                      ("passwd-equals-cid",
                       Boolean'Image (Password = CID))
                    & Dasyure_Log.Field
                      ("passwd-equals-client-secret",
                       Boolean'Image
                         (Password = String_Field (App, "client_secret")))
                    & Password_Hash_Diagnostics (Hash),
                  Required_Fields =>
                    "login,login-mask,raw-login-mask,passwd-mask,"
                    & "passwd-bytes,passwd-equals-cid,"
                    & "passwd-equals-client-secret,hash-format,"
                    & "hash-bytes,hash-colon,nonce-bytes,digest-bytes");
               return Failure ("password");
            end if;
         end;

         declare
            Code : constant String := Random_String ("oauth-code");
         begin
            Add_Pending_Code
              (App, Code, To_String (User.UID),
               Narrow_Scopes (Asked_Scope, App_Scopes (App)));
            App := Dasyure_JSON.With_Field (App, "ui_nonce", Dasyure_JSON.Create (""));

            if not App_Save (Config, CID, App) then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "text/html");
            end if;

            Dasyure_Log.Debug_XULF
              (Context => "oauth.login",
               Event   => "accepted",
               Reason  => "credentials-accepted",
               File    => "src/http/dasyure_oauth.adb",
               Line    => 669,
               Site    => "xulf-3346014e-8791-4d44-b37a-c6f0e93b3f35",
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("cid-bytes", CID'Length)
                 & Dasyure_Log.Field ("redir-bytes", Redir'Length)
                 & Dasyure_Log.Field ("state-bytes", State'Length)
                 & Dasyure_Log.Field ("nonce-bytes", Nonce'Length)
                 & Dasyure_Log.Field
                   ("nonce-match",
                    Boolean'Image
                      (Nonce /= ""
                       and then String_Field (App, "ui_nonce") = Nonce))
                 & Dasyure_Log.Field ("code-bytes", Code'Length)
                 & Dasyure_Log.Field
                   ("oob", Boolean'Image (OAuth_Is_OOB_Redirect (Redir))),
               Required_Fields =>
                 "uid,cid-bytes,redir-bytes,state-bytes,nonce-bytes,"
                 & "nonce-match,code-bytes,oob");

            declare
               Target : Unbounded_String :=
                 To_Unbounded_String (Code);
               Result : Dasyure_HTTP_Response.Data;
            begin
               if not OAuth_Is_OOB_Redirect (Redir) then
                  Target := To_Unbounded_String
                    (Redir
                     & OAuth_Redirect_Code_Separator (Redir)
                     & "code="
                     & Code);
               end if;

               if OAuth_State_Provided (State) then
                  Append (Target, "&state=");
                  Append (Target, State);
               end if;

               if OAuth_Is_OOB_Redirect (Redir) then
                  --  Out of band means the user copies this by hand, so
                  --  it is a string to read, not a document.  As HTML it
                  --  carried "state" through unescaped, which is the
                  --  client's text on our page.
                  return Dasyure_HTTP_Response.Build
                    ("text/plain; charset=utf-8", To_String (Target));
               end if;

               Result := Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S303, To_String (Target), "text/html");
               Dasyure_HTTP_Response.Set_Location (Result, To_String (Target));
               return Result;
            end;
         end;
      end;
   end Login_Post;

   function Token_Post
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Data    : Dasyure_JSON.Value;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Grant_Type : constant String :=
        Post_Parameter (Request, Payload, Data, "grant_type");
      Initial_Code : constant String :=
        Post_Parameter (Request, Payload, Data, "code");
      Client_ID : constant String :=
        Post_Parameter (Request, Payload, Data, "client_id");
      Body_Client_Secret : constant String :=
        Post_Parameter (Request, Payload, Data, "client_secret");
      Client_Secret : constant String :=
        (if Body_Client_Secret /= ""
         then Body_Client_Secret
         elsif Dasyure_HTTP_Request.Authorization_Mode (Request) = Dasyure_HTTP_Request.Basic
         then Dasyure_HTTP_Request.Authorization_Password (Request)
         else "");
      Redirect_URI : constant String :=
        Post_Parameter (Request, Payload, Data, "redirect_uri");
      Scope : constant String :=
        Post_Parameter (Request, Payload, Data, "scope");
      Code : constant String :=
        (if Grant_Type = "authorization_code" then Initial_Code else "");
      App : Dasyure_JSON.Value;
      UID : Unbounded_String;
      Code_Scope : Unbounded_String;
   begin
      if not OAuth_Token_Arguments_OK
        (Grant_Type, Code, Client_ID, Client_Secret, Redirect_URI)
      then
         Dasyure_Log.Debug_XULF
           (Context => "oauth.token",
            Event   => "failed",
            Reason  => "arguments",
            File    => "src/http/dasyure_oauth.adb",
            Line    => 757,
            Site    => "xulf-a62d60d2-c8a7-4f9d-a05c-99b070e8c87e",
            Extra   =>
              Dasyure_Log.Field ("grant-bytes", Grant_Type'Length)
              & Dasyure_Log.Field ("code-bytes", Code'Length)
              & Dasyure_Log.Field ("cid-bytes", Client_ID'Length)
              & Dasyure_Log.Field
                ("secret-present", Boolean'Image (Client_Secret /= ""))
              & Dasyure_Log.Field
                ("secret-mask", Dasyure_Log.Masked (Client_Secret))
              & Dasyure_Log.Field ("redir-bytes", Redirect_URI'Length),
            Required_Fields =>
              "grant-bytes,code-bytes,cid-bytes,secret-present,"
              & "secret-mask,redir-bytes");
         return HTML_Bad_Request;
      end if;

      if not App_Get (Config, Client_ID, App)
        or else not Client_Secret_Matches
          (String_Field (App, "client_secret"), Client_Secret)
      then
         Dasyure_Log.Debug_XULF
           (Context => "oauth.token",
            Event   => "failed",
            Reason  => "client",
            File    => "src/http/dasyure_oauth.adb",
            Line    => 781,
            Site    => "xulf-3f46bfdd-78e0-475b-95b7-823af00becd0",
            Extra   =>
              Dasyure_Log.Field ("cid-bytes", Client_ID'Length)
              & Dasyure_Log.Field
                ("secret-present", Boolean'Image (Client_Secret /= ""))
              & Dasyure_Log.Field
                ("secret-mask", Dasyure_Log.Masked (Client_Secret)),
            Required_Fields => "cid-bytes,secret-present,secret-mask");
         return HTML_Unauthorized;
      end if;

      if not Dasyure_OAuth_Helpers.Redirect_URI_Matches
        (String_Field (App, "redirect_uri"), Redirect_URI)
      then
         Dasyure_Log.Debug_XULF
           (Context => "oauth.token",
            Event   => "failed",
            Reason  => "redirect-uri-mismatch",
            File    => "src/http/dasyure_oauth.adb",
            Line    => 784,
            Site    => "xulf-6c2e9f4d-8a1b-4e7c-9d3a-5f8b2c6e1a90",
            Extra   =>
              Dasyure_Log.Field ("cid-bytes", Client_ID'Length)
              & Dasyure_Log.Field ("redir-bytes", Redirect_URI'Length),
            Required_Fields => "cid-bytes,redir-bytes");
         return HTML_Unauthorized;
      end if;

      --  client_credentials speaks for the app alone: the token names no
      --  user.  A code names the user who signed in to obtain it.
      if Grant_Type = "authorization_code" then
         declare
            Pending : Dasyure_JSON.Value;
         begin
            if not Pending_Code (App, Code, Pending) then
               return HTML_Unauthorized;
            end if;
            UID := To_Unbounded_String (String_Field (Pending, "uid"));
            Code_Scope :=
              To_Unbounded_String (String_Field (Pending, "scope"));
         end;
      else
         Code_Scope := To_Unbounded_String (App_Scopes (App));
      end if;

      declare
         Token : constant String := Random_String ("token");
         --  The request may narrow what was consented to, never widen it.
         Granted : constant String :=
           (if To_String (Code_Scope) = "" then ""
            else Narrow_Scopes (Scope, To_String (Code_Scope)));
         Response_Payload : constant String :=
           "{""access_token"":"
           & JSON_String (Token)
           & ",""token_type"":""Bearer"","
           & """created_at"":"
           & Integer_Image (Unix_Seconds)
           & ",""scope"":"
           & JSON_String (Granted)
           & "}";
      begin
         -- The code is single-use: clear it before issuing the token so a
         -- second exchange attempt with the same code (or a replay of this
         -- same request) no longer satisfies Authorization_Code_Valid.
         Drop_Pending_Code (App, Code);
         if not App_Save (Config, Client_ID, App) then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;

         if Store_Token
           (Config, Token, Client_ID, Client_Secret,
            To_String (UID), Code, Granted)
         then
            Dasyure_Log.Debug_XULF
              (Context => "oauth.token",
               Event   => "issued",
               Reason  => "token-stored",
               File    => "src/http/dasyure_oauth.adb",
               Line    => 813,
               Site    => "xulf-d87d2532-85cf-4448-801d-53152bbd1416",
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (UID))
                 & Dasyure_Log.Field ("cid-bytes", Client_ID'Length)
                 & Dasyure_Log.Field ("scope-bytes", Scope'Length)
                 & Dasyure_Log.Field ("code-bytes", Code'Length)
                 & Dasyure_Log.Field ("token-bytes", Token'Length)
                 & Dasyure_Log.Field
                   ("token-mask", Dasyure_Log.Masked (Token)),
               Required_Fields =>
                 "uid,cid-bytes,scope-bytes,code-bytes,"
                 & "token-bytes,token-mask");
            declare
               Result : Dasyure_HTTP_Response.Data :=
                 Dasyure_HTTP_Response.Build ("application/json", Response_Payload);
            begin
               -- Same reasoning as Dasyure_Auth.Set_UI_Session: the
               -- guard cookie's job ends once a real credential (here,
               -- the OAuth access token) has been issued.
               Dasyure_HTTP_Response.Add_Header
                 (Result,
                  "Set-Cookie",
                  Dasyure_Session_Helpers.Clear_Cookie_Header
                    (Dasyure_Rate_Limit.Guard_Cookie_Name,
                     To_String (Config.Protocol) = "https"));
               return Result;
            end;
         end if;

         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
      end;
   end Token_Post;

   function Revoke_Post
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Data    : Dasyure_JSON.Value;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Token_ID : constant String :=
        Post_Parameter (Request, Payload, Data, "token");
      Client_ID : constant String :=
        Post_Parameter (Request, Payload, Data, "client_id");
      Client_Secret : constant String :=
        Post_Parameter (Request, Payload, Data, "client_secret");
      Token : Dasyure_JSON.Value;
   begin
      if not OAuth_Revoke_Arguments_OK
        (Token_ID, Client_ID, Client_Secret)
      then
         return HTML_Forbidden;
      end if;

      if not Token_Get (Config, Token_ID, Token)
        or else not Client_Secret_Matches
          (String_Field (Token, "client_secret"), Client_Secret)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "{}", "application/json");
      end if;

      --  The application to remove is the one the token belongs to, read
      --  back from the token itself.  Taking it from the request let a
      --  caller who held one valid token name any other client and have
      --  it deleted.
      if not Token_Delete (Config, Token_ID)
        or else not App_Delete (Config, String_Field (Token, "client_id"))
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
      end if;

      return Dasyure_HTTP_Response.Build ("application/json", "{}");
   end Revoke_Post;

   function X_Snac_Get_Token_Post
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Data    : Dasyure_JSON.Value;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Raw_Login : constant String :=
        Post_Parameter (Request, Payload, Data, "login");
      Login    : constant String :=
        OAuth_Canonical_Login
          (Raw_Login, To_String (Config.Host));
      Password : constant String :=
        Post_Parameter (Request, Payload, Data, "passwd");
      Default_Body : constant String :=
        OAuth_Login_Page
          (Config, "LOGIN INCORRECT", "oauth/x-snac-get-token", "", "", "", "");

      function Failure (Reason : String) return Dasyure_HTTP_Response.Data is
      begin
         Dasyure_Log.Debug_XULF
           (Context => "oauth.x-snac-get-token",
            Event   => "failed",
            Reason  => Reason,
            File    => "src/http/dasyure_oauth.adb",
            Line    => 896,
            Site    => "xulf-1aea12c2-3c91-4069-a088-e6092a404d7b",
            Extra   =>
              OAuth_Credential_Diagnostics (Raw_Login, Login, Password)
              & Dasyure_Log.Field
                ("payload-bytes", Payload'Length)
              & Dasyure_Log.Field
                ("raw-login-bytes", Raw_Login'Length)
              & Dasyure_Log.Field
                ("login-bytes", Login'Length)
              & Dasyure_Log.Field
                ("passwd-bytes", Password'Length)
              & Dasyure_Log.Field
                ("passwd-present", Boolean'Image (Password /= "")),
            Required_Fields =>
              "login,login-mask,raw-login-mask,passwd-mask,"
              & "payload-bytes,raw-login-bytes,login-bytes,"
              & "passwd-bytes,passwd-present");

         return Dasyure_HTTP_Response.Build ("text/html", Default_Body);
      end Failure;
   begin
      if not OAuth_Basic_Login_Arguments_OK (Login, Password) then
         return Failure ("arguments");
      end if;

      declare
         User : Dasyure_Storage.User;
      begin
         if not Dasyure_Storage.Open_User (Config, Login, User) then
            return Failure ("open-user");
         end if;
         --  Nobody logs into a feed account (doc/feed-actors.md).
         if User.Feed then
            return Failure ("feed-account");
         end if;

         declare
            Hash : constant String := To_String (User.Passwd_Hash);
            Cookie : constant String :=
              Dasyure_Rate_Limit.Guard_Cookie_Value (Request);
         begin
            if Cookie = "" then
               return Dasyure_Rate_Limit.Guard_Cookie_Priming_Redirect
                 ("/oauth/dasyure-ui-login", Config);
            end if;

            if not Dasyure_Auth.Check_Password
              (Config, To_String (User.UID), Password, Hash, Cookie)
            then
               Dasyure_Log.Debug_XULF
                 (Context => "oauth.x-snac-get-token",
                  Event   => "password-check",
                  Reason  => "mismatch",
                  File    => "src/http/dasyure_oauth.adb",
                  Line    => 939,
                  Site    => "xulf-0ea4a9f5-8f76-400c-9178-a65250088b29",
                  Extra   =>
                    OAuth_Credential_Diagnostics
                      (Raw_Login, Login, Password)
                    & Dasyure_Log.Field ("passwd-bytes", Password'Length)
                    & Password_Hash_Diagnostics (Hash),
                  Required_Fields =>
                    "login,login-mask,raw-login-mask,passwd-mask,"
                    & "passwd-bytes,hash-format,hash-bytes,"
                    & "hash-colon,nonce-bytes,digest-bytes");
               return Failure ("password");
            end if;
         end;

         declare
            Token : constant String :=
              Random_String ("x-snac-get-token");
         begin
            if Store_Token
              (Config,
               Token,
               "snac-client",
               "",
               To_String (User.UID),
               "",
               All_Scopes)
            then
               return Dasyure_HTTP_Response.Build ("text/plain", Token);
            end if;

            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "text/html");
         end;
      end;
   end X_Snac_Get_Token_Post;

   function Dasyure_UI_Login_Post
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Data    : Dasyure_JSON.Value;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Raw_Login : constant String :=
        Post_Parameter (Request, Payload, Data, "login");
      Login    : constant String :=
        OAuth_Canonical_Login
          (Raw_Login, To_String (Config.Host));
      Password : constant String :=
        Post_Parameter (Request, Payload, Data, "passwd");
      Default_Body : constant String :=
        OAuth_Login_Page
          (Config, "LOGIN INCORRECT", "oauth/dasyure-ui-login", "", "", "", "");

      function Failure (Reason : String) return Dasyure_HTTP_Response.Data is
      begin
         Dasyure_Log.Debug_XULF
           (Context => "oauth.dasyure-ui-login",
            Event   => "failed",
            Reason  => Reason,
            File    => "src/http/dasyure_oauth.adb",
            Line    => 990,
            Site    => "xulf-57cc5bd7-0242-42a1-b452-1bfe6d9cc672",
            Extra   =>
              OAuth_Credential_Diagnostics (Raw_Login, Login, Password)
              & Dasyure_Log.Field
                ("payload-bytes", Payload'Length)
              & Dasyure_Log.Field
                ("raw-login-bytes", Raw_Login'Length)
              & Dasyure_Log.Field
                ("login-bytes", Login'Length)
              & Dasyure_Log.Field
                ("passwd-bytes", Password'Length)
              & Dasyure_Log.Field
                ("passwd-present", Boolean'Image (Password /= "")),
            Required_Fields =>
              "login,login-mask,raw-login-mask,passwd-mask,"
              & "payload-bytes,raw-login-bytes,login-bytes,"
              & "passwd-bytes,passwd-present");

         return Dasyure_HTTP_Response.Build ("text/html", Default_Body);
      end Failure;
   begin
      if not OAuth_Basic_Login_Arguments_OK (Login, Password) then
         return Failure ("arguments");
      end if;

      declare
         User : Dasyure_Storage.User;
      begin
         if not Dasyure_Storage.Open_User (Config, Login, User) then
            return Failure ("open-user");
         end if;
         --  Nobody logs into a feed account (doc/feed-actors.md).
         if User.Feed then
            return Failure ("feed-account");
         end if;

         declare
            Hash : constant String := To_String (User.Passwd_Hash);
            Cookie : constant String :=
              Dasyure_Rate_Limit.Guard_Cookie_Value (Request);
         begin
            if Cookie = "" then
               return Dasyure_Rate_Limit.Guard_Cookie_Priming_Redirect
                 ("/oauth/dasyure-ui-login", Config);
            end if;

            if not Dasyure_Auth.Check_Password
              (Config, To_String (User.UID), Password, Hash, Cookie)
            then
               Dasyure_Log.Debug_XULF
                 (Context => "oauth.dasyure-ui-login",
                  Event   => "password-check",
                  Reason  => "mismatch",
                  File    => "src/http/dasyure_oauth.adb",
                  Line    => 1033,
                  Site    => "xulf-c2abe0d2-7141-4c89-ab05-ece40c28007d",
                  Extra   =>
                    OAuth_Credential_Diagnostics
                      (Raw_Login, Login, Password)
                    & Dasyure_Log.Field ("passwd-bytes", Password'Length)
                    & Password_Hash_Diagnostics (Hash),
                  Required_Fields =>
                    "login,login-mask,raw-login-mask,passwd-mask,"
                    & "passwd-bytes,hash-format,hash-bytes,"
                    & "hash-colon,nonce-bytes,digest-bytes");
               return Failure ("password");
            end if;
         end;

         declare
            Target : constant String := "/" & To_String (User.UID) & "/admin";
            Result : Dasyure_HTTP_Response.Data :=
              Dasyure_HTTP_Response.Acknowledge
                (Dasyure_HTTP_Messages.S303, Target, "text/html; charset=utf-8");
         begin
            Dasyure_HTTP_Response.Set_Location (Result, Target);
            Dasyure_Auth.Set_UI_Session (Result, User, Config);
            return Result;
         end;
      end;
   end Dasyure_UI_Login_Post;

   function Handle_Post
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Data    : Dasyure_JSON.Value;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      URI : constant String := Strip_Query (Dasyure_HTTP_Request.URI (Request));
   begin
      if URI = "/oauth/x-snac-login" then
         return Login_Post (Request, Payload, Data, Config);
      elsif URI = "/oauth/token" then
         return Token_Post (Request, Payload, Data, Config);
      elsif URI = "/oauth/revoke" then
         return Revoke_Post (Request, Payload, Data, Config);
      elsif URI = "/oauth/x-snac-get-token" then
         return X_Snac_Get_Token_Post (Request, Payload, Data, Config);
      elsif URI = "/oauth/dasyure-ui-login"
        or else URI = Dasyure_Legacy_Names.Previous_Login_Path
      then
         return Dasyure_UI_Login_Post (Request, Payload, Data, Config);
      end if;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "text/html");
   end Handle_Post;
end Dasyure_OAuth;
