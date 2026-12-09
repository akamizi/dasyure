with Stabbypossum_Legacy_Fields;
with Ada.Calendar;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Exceptions;

with Stabbypossum_HTTP_Fields;
with Stabbypossum_HTTP_Messages;
with Stabbypossum_JSON;

with Stabbypossum_Cookie_Helpers;
with Stabbypossum_FS;

with Stabbypossum_JSON_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Number_Format_Helpers;
with Stabbypossum_Password_Hash;
with Stabbypossum_Rate_Limit;
with Stabbypossum_Rate_Limit_Helpers;
with Stabbypossum_Session_Helpers;
with Stabbypossum_String_Helpers;
with Stabbypossum_Unpredictable_Token;

package body Stabbypossum_Auth is
   use type Stabbypossum_JSON.Value_Kind;
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Stabbypossum_HTTP_Request.Authorization_Type;

   UI_Cookie_Name : constant String := "instance_ui";
   UI_Session_Token_Length : constant := 32;

   -- UI sessions are stored, revocable, unpredictable tokens, mirroring the
   -- OAuth token storage pattern in oauth.adb -- not a value deterministically
   -- re-derivable from account credentials. The old scheme
   -- (UID & ":" & SHA256("stabbypossum-ui:" & host & ":" & uid & ":" &
   -- passwd_hash)) produced the exact same cookie every time a given user
   -- logged in, with no server-side record and therefore no way to revoke a
   -- single session; the only way to invalidate it was a password change.

   function UI_Session_Dir
     (Config : Stabbypossum_Server_Config.Server_Config) return String
   is
   begin
      return Ada.Directories.Compose
        (To_String (Config.Basedir), "ui-session");
   end UI_Session_Dir;

   function UI_Session_Path
     (Config : Stabbypossum_Server_Config.Server_Config;
      Token  : String) return String
   is
   begin
      return Ada.Directories.Compose
        (UI_Session_Dir (Config), Token & ".json");
   end UI_Session_Path;

   function UI_Session_Created_Unix_Seconds return Long_Long_Integer is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
   begin
      return Long_Long_Integer (Ada.Calendar.Clock - Epoch);
   end UI_Session_Created_Unix_Seconds;

   function Store_UI_Session_Token
     (Config : Stabbypossum_Server_Config.Server_Config;
      Token  : String;
      UID    : String) return Boolean
   is
      Dir : constant String := UI_Session_Dir (Config);
      Payload : constant String :=
        "{""uid"":" & Stabbypossum_JSON_Helpers.JSON_String (UID)
        & ",""created"":"
        & Stabbypossum_Number_Format_Helpers.Zero_Pad
            (UI_Session_Created_Unix_Seconds, 1)
        & "}";
   begin
      if not Stabbypossum_FS.Create_Path_Under (To_String (Config.Basedir), Dir)
      then
         return False;
      end if;

      return Stabbypossum_FS.Write_Text_File_Under
        (Dir, UI_Session_Path (Config, Token), Payload);
   end Store_UI_Session_Token;

   function Delete_UI_Session_Token
     (Config : Stabbypossum_Server_Config.Server_Config;
      Token  : String) return Boolean
   is
   begin
      if not Stabbypossum_String_Helpers.Is_Hex_String (Token) then
         return False;
      end if;

      return Stabbypossum_FS.Delete_File_Under
        (UI_Session_Dir (Config), UI_Session_Path (Config, Token));
   end Delete_UI_Session_Token;

   function UI_Session_Token_UID
     (Config : Stabbypossum_Server_Config.Server_Config;
      Token  : String) return String
   is
      use Stabbypossum_JSON;
   begin
      if not Stabbypossum_String_Helpers.Is_Hex_String (Token) then
         return "";
      end if;

      declare
         Path : constant String := UI_Session_Path (Config, Token);
      begin
         if not Stabbypossum_FS.Exists_Under (UI_Session_Dir (Config), Path)
         then
            return "";
         end if;

         declare
            Data : constant Stabbypossum_JSON.Value :=
              Read (Stabbypossum_FS.Read_Text_File_Under
                      (UI_Session_Dir (Config), Path));
         begin
            if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value
              or else not Stabbypossum_JSON.Has_Field (Data, "uid")
              or else not Stabbypossum_JSON.Has_Field (Data, "created")
            then
               return "";
            end if;

            if Stabbypossum_Session_Helpers.Session_Expired
              (Created_Unix_Seconds => Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (Data, "created")),
               Now_Unix_Seconds     => UI_Session_Created_Unix_Seconds)
            then
               declare
                  Deleted : constant Boolean :=
                    Delete_UI_Session_Token (Config, Token);
               begin
                  Stabbypossum_Log.Debug_XULF
                    (Context => "auth.ui-session",
                     Event   => "expired",
                     Reason  => "normal-flow",
                     File    => "src/security/stabbypossum_auth.adb",
                     Line    => 118,
                     Site    => "xulf-4a8e2c6d-9f1b-4e3a-8c5d-2b7f9a1e6c34",
                     Extra   =>
                       Stabbypossum_Log.Field ("deleted", Boolean'Image (Deleted)),
                     Required_Fields => "deleted");
               end;
               return "";
            end if;

            return Stabbypossum_JSON.Get (Data, "uid");
         end;
      end;
   exception
      when others =>
         return "";
   end UI_Session_Token_UID;

   function Cookie_Value
     (Header : String;
      Name   : String) return String
   is
   begin
      return Stabbypossum_Cookie_Helpers.Cookie_Value (Header, Name);
   end Cookie_Value;

   --  The session a browser holds, under the cookie name an older
   --  release set if it has none under the current one.
   function UI_Cookie (Header : String) return String is
      Current : constant String := Cookie_Value (Header, UI_Cookie_Name);
   begin
      return
        (if Current /= "" then Current
         else Cookie_Value
           (Header, Stabbypossum_Legacy_Fields.Legacy (UI_Cookie_Name)));
   end UI_Cookie;

   -- Raw hash comparison, no throttle attached. The only caller is
   -- Check_Password, after its gate has decided the attempt may
   -- proceed, so every login surface is throttled including the
   -- snac2-compatible x-snac-get-token endpoint, which asks for the
   -- guard cookie like the rest.
   --
   -- This comment used to say the opposite, describing a compatibility
   -- exception that the code no longer makes. A security audit read it
   -- and reported the endpoint as unthrottled, which cost somebody an
   -- afternoon: a stale comment about a defence is worse than none.
   function Verify_Password_Hash
     (UID, Password, Hash : String) return Boolean
   is
   begin
      return Stabbypossum_Password_Hash.Verify (UID, Password, Hash);
   end Verify_Password_Hash;

   -- Brute-force defense lives in Stabbypossum_Rate_Limit now. Cookie here
   -- is already the *verified* guard-cookie token (Stabbypossum_Rate_Limit.
   -- Guard_Cookie_Value returns "" for anything unsigned, so a forged or
   -- self-chosen cookie is indistinguishable from no cookie at all). A
   -- request with no verified cookie is never allowed to compare a
   -- password, full stop -- decided exactly once by the proven
   -- Stabbypossum_Rate_Limit_Helpers.Login_Gate_Decision, not by an ad-hoc
   -- "if Cookie /= """" then ..." here. There is deliberately no shared
   -- fallback budget for the no-cookie case (an earlier version of this
   -- check had one): a single shared counter meant one attacker, with no
   -- identity of their own to be scoped to, could exhaust it and lock
   -- every other caller out of logging in at all. Every Check_Password
   -- caller (HTTP Basic via Login, the OAuth password grant, the UI
   -- session login) passes its request's guard cookie value through so
   -- this one function is the single choke point for the gate check and
   -- the failure/success recording alike.
   function Check_Password
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String;
      Hash     : String;
      Cookie   : String) return Boolean
   is
      Has_Cookie : constant Boolean := Cookie /= "";
      Tier : constant Stabbypossum_Rate_Limit_Helpers.Request_Tier :=
        Stabbypossum_Rate_Limit_Helpers.Classify_Tier
          (Has_Valid_Token  => False,
           Has_Guard_Cookie => Has_Cookie);
      Tier2_Allowed : constant Boolean :=
        Has_Cookie and then Stabbypossum_Rate_Limit.Cookie_Attempt_Allowed (Cookie);
      Gate_Open : constant Boolean :=
        Stabbypossum_Rate_Limit_Helpers.Login_Gate_Decision (Tier, Tier2_Allowed);
   begin
      if not Gate_Open then
         Stabbypossum_Log.Info_XULF
           (Context => "auth.throttle",
            Event   => "reject",
            Reason  =>
              (if Has_Cookie
               then "too-many-recent-failures" else "no-guard-cookie"),
            File    => "src/security/stabbypossum_auth.adb",
            Line    => 187,
            Site    => "xulf-2e6b8a4d-7c1f-4b9e-8d3a-5f7c2b6e9a41",
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,retry");
         return False;
      end if;

      -- Gate_Open implies Tier = Guarded (Login_Gate_Decision's
      -- postcondition), i.e. Has_Cookie: every branch below can assume a
      -- verified guard cookie is present.

      declare
         OK : constant Boolean := Verify_Password_Hash (UID, Password, Hash);
      begin
         if OK then
            Stabbypossum_Rate_Limit.Record_Cookie_Success (Cookie);

            --  The password is right, so this is the one moment we are
            --  allowed to write a better hash for it: an account still
            --  carrying the old SHA1 form moves to scrypt here, once,
            --  without anybody being asked anything.
            if Stabbypossum_Password_Hash.Needs_Upgrade (Hash) then
               declare
                  Moved : constant Boolean :=
                    Stabbypossum_Storage.Upgrade_Password_Hash
                      (Config, UID, Password);
               begin
                  Stabbypossum_Log.Debug_XULF
                    (Context => "auth.password",
                     Event   => "hash-upgrade",
                     Reason  =>
                       (if Moved then "rewritten-as-scrypt"
                        else "rewrite-failed"),
                     File    => "src/security/stabbypossum_auth.adb",
                     Line    => 0,
                     Site    => "xulf-7c3a1d95-4e2b-4a86-9f10-2b6d8e4a0c57",
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", UID)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields => "uid,retry");
               end;
            end if;
         else
            Stabbypossum_Rate_Limit.Record_Cookie_Failure (Cookie);
         end if;

         return OK;
      end;
   end Check_Password;

   function Login
     (Request : Stabbypossum_HTTP_Request.Data;
      User    : Stabbypossum_Storage.User;
      Config  : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
      UID      : constant String := To_String (User.UID);
      Auth_UID : constant String := Stabbypossum_HTTP_Request.Authorization_Name (Request);
      Password : constant String :=
        Stabbypossum_HTTP_Request.Authorization_Password (Request);
      Hash     : constant String := To_String (User.Passwd_Hash);
      Cookie   : constant String :=
        Stabbypossum_Rate_Limit.Guard_Cookie_Value (Request);
      OK       : constant Boolean :=
        Stabbypossum_HTTP_Request.Authorization_Mode (Request) = Stabbypossum_HTTP_Request.Basic
        and then Auth_UID = UID
        --  Nobody logs into a feed account (doc/feed-actors.md).
        and then not User.Feed
        and then Check_Password (Config, UID, Password, Hash, Cookie);
   begin
      if OK then
         Stabbypossum_Log.Debug_XULF
           (Context => "auth.login",
            Event   => "success",
            Reason  => "basic-auth-accepted",
            File    => "src/security/stabbypossum_auth.adb",
            Line    => 138,
            Site    => "xulf-a42574d4-4e53-4cb9-8678-f124245a253f",
            Extra   => Stabbypossum_Log.Field ("uid", UID),
            Required_Fields => "uid");
      else
         Stabbypossum_Log.Debug_XULF
           (Context => "auth.login",
            Event   => "failed",
            Reason  => "credentials",
            File    => "src/security/stabbypossum_auth.adb",
            Line    => 147,
            Site    => "xulf-0f63f234-0a41-4df1-825f-2386a7073a63",
            Extra   => Stabbypossum_Log.Field ("uid", UID),
            Required_Fields => "uid");
      end if;

      return OK;
   end Login;

   function Config_Uses_Secure_Cookie
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
   begin
      return To_String (Config.Protocol) = "https";
   end Config_Uses_Secure_Cookie;

   procedure Set_UI_Session
     (Response : in out Stabbypossum_HTTP_Response.Data;
      User     : Stabbypossum_Storage.User;
      Config   : Stabbypossum_Server_Config.Server_Config)
   is
      UID   : constant String := To_String (User.UID);
      Token : constant String :=
        Stabbypossum_Unpredictable_Token.Random_Hex (UI_Session_Token_Length);
   begin
      if not Store_UI_Session_Token (Config, Token, UID) then
         Stabbypossum_Log.Debug_XULF
           (Context => "auth.ui-session",
            Event   => "issue-failed",
            Reason  => "store-failed",
            File    => "src/security/stabbypossum_auth.adb",
            Line    => 214,
            Site    => "xulf-2f9a6a4e-8c3f-4a3a-9f4b-6a2b1e7c9d31",
            Extra   => Stabbypossum_Log.Field ("uid", UID),
            Required_Fields => "uid");
         return;
      end if;

      Stabbypossum_HTTP_Response.Add_Header
        (Response,
         "Set-Cookie",
         Stabbypossum_Session_Helpers.Set_Cookie_Header
           (UI_Cookie_Name, Token, Config_Uses_Secure_Cookie (Config)));

      -- The guard cookie's only job was bridging the login handshake;
      -- once a real session exists there is no reason to keep sending
      -- it, and Stabbypossum_Rate_Limit's gate no longer needs it either
      -- (a valid session now classifies this browser as authenticated).
      Stabbypossum_HTTP_Response.Add_Header
        (Response,
         "Set-Cookie",
         Stabbypossum_Session_Helpers.Clear_Cookie_Header
           (Stabbypossum_Rate_Limit.Guard_Cookie_Name,
            Config_Uses_Secure_Cookie (Config)));

      Stabbypossum_Log.Debug_XULF
        (Context => "auth.ui-session",
         Event   => "issued",
         Reason  => "normal-flow",
         File    => "src/security/stabbypossum_auth.adb",
         Line    => 225,
         Site    => "xulf-7d5e9c2a-1b4f-4e8a-9c6d-3f8a2b7e5c14",
         Extra   => Stabbypossum_Log.Field ("uid", UID),
         Required_Fields => "uid");
   end Set_UI_Session;

   procedure Clear_UI_Session
     (Request  : Stabbypossum_HTTP_Request.Data;
      Response : in out Stabbypossum_HTTP_Response.Data;
      Config   : Stabbypossum_Server_Config.Server_Config)
   is
      Header : constant String :=
        Stabbypossum_HTTP_Fields.Get_Values (Stabbypossum_HTTP_Request.Header (Request), "cookie");
      Token : constant String := UI_Cookie (Header);
   begin
      if Token /= "" then
         declare
            Deleted : constant Boolean :=
              Delete_UI_Session_Token (Config, Token);
         begin
            Stabbypossum_Log.Debug_XULF
              (Context => "auth.ui-session",
               Event   => "revoked",
               Reason  => (if Deleted then "normal-flow" else "delete-failed"),
               File    => "src/security/stabbypossum_auth.adb",
               Line    => 245,
               Site    => "xulf-9b3c7e1a-4d2f-4a6b-8e9c-1f7a5c3b9e62",
               Extra   => Stabbypossum_Log.Field ("deleted", Boolean'Image (Deleted)),
               Required_Fields => "deleted");
         end;
      end if;

      Stabbypossum_HTTP_Response.Add_Header
        (Response,
         "Set-Cookie",
         Stabbypossum_Session_Helpers.Clear_Cookie_Header
           (UI_Cookie_Name, Config_Uses_Secure_Cookie (Config)));
   end Clear_UI_Session;

   function UI_Session_UID
     (Request           : Stabbypossum_HTTP_Request.Data;
      Config            : Stabbypossum_Server_Config.Server_Config;
      Require_UI_Header : Boolean := True) return String
   is
      Header : constant String :=
        Stabbypossum_HTTP_Fields.Get_Values (Stabbypossum_HTTP_Request.Header (Request), "cookie");
      Is_UI : constant Boolean :=
        Stabbypossum_HTTP_Fields.Get_Values
          (Stabbypossum_HTTP_Request.Header (Request), "x-instance-ui") = "1"
        or else Stabbypossum_HTTP_Fields.Get_Values
          (Stabbypossum_HTTP_Request.Header (Request),
           Stabbypossum_Legacy_Fields.Legacy ("x-instance-ui")) = "1";
      Session : constant String := UI_Cookie (Header);
      User : Stabbypossum_Storage.User;
   begin
      if Require_UI_Header and then not Is_UI then
         return "";
      end if;

      if Header = "" then
         Stabbypossum_Log.Debug_XULF
           (Context => "auth.ui-session",
            Event   => "reject",
            Reason  => "no-cookie-header",
            File    => "src/security/stabbypossum_auth.adb",
            Line    => 199,
            Site    => "xulf-b5074cc1-50e5-40f6-9c85-8219e3ea2ff3",
            Extra   =>
              Stabbypossum_Log.Field ("is-ui", Boolean'Image (Is_UI))
              & Stabbypossum_Log.Field ("header-bytes", Header'Length)
              & Stabbypossum_Log.Field ("session-bytes", Session'Length),
            Required_Fields => "is-ui,header-bytes,session-bytes");
         return "";
      elsif Session = "" then
         Stabbypossum_Log.Debug_XULF
           (Context => "auth.ui-session",
            Event   => "reject",
            Reason  => "no-session-cookie",
            File    => "src/security/stabbypossum_auth.adb",
            Line    => 203,
            Site    => "xulf-62bd0d6a-19e2-4061-8f43-7fba7fba8ebd",
            Extra   =>
              Stabbypossum_Log.Field ("is-ui", Boolean'Image (Is_UI))
              & Stabbypossum_Log.Field ("header-bytes", Header'Length)
              & Stabbypossum_Log.Field ("session-bytes", Session'Length),
            Required_Fields => "is-ui,header-bytes,session-bytes");
         return "";
      end if;

      declare
         UID : constant String := UI_Session_Token_UID (Config, Session);
      begin
         if UID = "" then
            Stabbypossum_Log.Debug_XULF
              (Context => "auth.ui-session",
               Event   => "reject",
               Reason  => "unknown-or-expired-token",
               File    => "src/security/stabbypossum_auth.adb",
               Line    => 344,
               Site    => "xulf-429c9176-0de0-4559-84c2-b2993706cb9e",
               Extra   =>
                 Stabbypossum_Log.Field ("is-ui", Boolean'Image (Is_UI))
                 & Stabbypossum_Log.Field ("header-bytes", Header'Length)
                 & Stabbypossum_Log.Field ("session-bytes", Session'Length),
               Required_Fields => "is-ui,header-bytes,session-bytes");
            return "";
         end if;

         if Stabbypossum_Storage.Open_User (Config, UID, User) then
            return UID;
         end if;

         Stabbypossum_Log.Debug_XULF
           (Context => "auth.ui-session",
            Event   => "reject",
            Reason  => "user-open-failed",
            File    => "src/security/stabbypossum_auth.adb",
            Line    => 363,
            Site    => "xulf-c8efe35f-e347-40ce-893a-6bcbef44bdb8",
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("session-bytes", Session'Length),
            Required_Fields => "uid,session-bytes");
      end;

      return "";
   exception
      when E : others =>
         Stabbypossum_Log.Debug_XULF
           (Context => "auth.ui-session",
            Event   => "reject",
            Reason  => "exception",
            File    => "src/security/stabbypossum_auth.adb",
            Line    => 242,
            Site    => "xulf-1dd168d4-c5dd-416c-b5bb-f77173c43a5c",
            Extra   =>
              Stabbypossum_Log.Field ("error", Ada.Exceptions.Exception_Name (E))
              & Stabbypossum_Log.Field ("header-bytes", Header'Length)
              & Stabbypossum_Log.Field ("session-bytes", Session'Length),
            Required_Fields => "error,header-bytes,session-bytes");
         return "";
   end UI_Session_UID;

   function Unauthorized
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data
   is
      UID    : constant String := To_String (User.UID);
      Host   : constant String := To_String (Config.Host);
      Realm  : constant String := "@" & UID & "@" & Host & " snac login";
      Result : Stabbypossum_HTTP_Response.Data :=
        Stabbypossum_HTTP_Response.Acknowledge
          (Stabbypossum_HTTP_Messages.S401, UID, "text/html; charset=utf-8");
   begin
      Stabbypossum_HTTP_Response.Set_Authentication (Result, Realm, Stabbypossum_HTTP_Response.Basic);
      Stabbypossum_HTTP_Response.Update_Header
        (Result, "Cache-Control", "no-cache, must-revalidate, max-age=0");
      return Result;
   end Unauthorized;
end Stabbypossum_Auth;
