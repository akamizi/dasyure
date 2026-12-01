with Ada.Directories;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Strings.Unbounded;
with Ada.Strings.Fixed;
with Stabbypossum_SS_Watch;

with Stabbypossum_Actor;
with Stabbypossum_HTTP_Messages;
with Stabbypossum_JSON;
with Stabbypossum_Legacy_Names;

with Stabbypossum_ActivityPub;
with Stabbypossum_Authentication_Helpers;
with Stabbypossum_C2S_Congestion;
with Stabbypossum_C2S_Congestion_Helpers;
with Stabbypossum_FS;
with Stabbypossum_Form_Helpers;
with Stabbypossum_HTTP_Helpers;
with Stabbypossum_HTTP_Compression;
with Stabbypossum_HTTP_Strict;
with Stabbypossum_HTTP_Strict_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Mental_Health;
with Stabbypossum_MastoAPI;
with Stabbypossum_Rate_Limit;
with Stabbypossum_Remote_Emoji_Helpers;
with Stabbypossum_Request_Auth;
with Stabbypossum_Spool_IO.V2;
with Stabbypossum_String_Helpers;
with Stabbypossum_UI;
with Stabbypossum_Version;
with Stabbypossum_Webfinger;

package body Stabbypossum_HTTP is
   use Ada.Strings.Unbounded;
   use type Ada.Real_Time.Time;
   use type Stabbypossum_HTTP_Request.Request_Method;
   use type Stabbypossum_JSON.Value_Kind;

   Public_Content_Security_Policy : constant String :=
     Stabbypossum_HTTP_Helpers.Public_Content_Security_Policy ("");

   Admin_Content_Security_Policy : constant String :=
     "default-src 'none'; "
     & "script-src 'self'; "
     & "style-src 'self' 'unsafe-inline'; "
     & "font-src 'self' data:; "
     & "img-src 'self' https: data:; "
     & "media-src 'self' https:; "
     & "connect-src 'self'; "
     & "form-action 'self'; "
     & "base-uri 'self'; "
     & "frame-src 'none'; "
     & "frame-ancestors 'none'; "
     & "object-src 'none'";

   Permissions_Policy : constant String :=
     "camera=(), geolocation=(), microphone=(), payment=(), usb=()";

   Server_Config : Stabbypossum_Server_Config.Server_Config;

   procedure Initialize (Config : Stabbypossum_Server_Config.Server_Config) is
   begin
      Server_Config := Config;
   end Initialize;

   function Callback (Request : Stabbypossum_HTTP_Request.Data) return Stabbypossum_HTTP_Response.Data is
      URI : constant String := Stabbypossum_HTTP_Request.URI (Request);
      Method : constant Stabbypossum_HTTP_Request.Request_Method :=
        Stabbypossum_HTTP_Request.Method (Request);

      function Users_Redirect return Stabbypossum_HTTP_Response.Data is
         Location : constant String :=
           URI (URI'First + 6 .. URI'Last);
         Result : Stabbypossum_HTTP_Response.Data :=
           Stabbypossum_HTTP_Response.Acknowledge
             (Stabbypossum_HTTP_Messages.S302, "", "text/html; charset=utf-8");
      begin
         Stabbypossum_HTTP_Response.Set_Location (Result, Location);
         return Result;
      end Users_Redirect;

      --  Where a path an older release published lives now, or "": its
      --  pictures are in posts and profiles stored here and elsewhere,
      --  its login page in bookmarks.
      function Moved_Here return String is
         use Stabbypossum_Legacy_Names;
         Prefix : constant String := Legacy_Static_Prefix;
      begin
         if URI = Legacy_Login_Path then
            return "/oauth/stabbypossum-ui-login";
         elsif URI'Length <= Prefix'Length
           or else URI (URI'First .. URI'First + Prefix'Length - 1) /= Prefix
         then
            return "";
         end if;
         declare
            Rest : constant String :=
              URI (URI'First + Prefix'Length .. URI'Last);
         begin
            --  Only a plain path goes back out in a header.
            for Ch of Rest loop
               if Ch not in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
                 | '.' | '_' | '-' | '/'
               then
                  return "";
               end if;
            end loop;
            return
              (if Rest = "default-icon.jpg"
               then "/static/stabbypossum/default-icon.png"
               elsif Rest = "default-icon-white.svg"
                 or else Rest = "default-icon-black.svg"
               then "/static/stabbypossum/emblem.png"
               else "/static/stabbypossum/" & Rest);
         end;
      end Moved_Here;

      function Moved_Response return Stabbypossum_HTTP_Response.Data is
         Result : Stabbypossum_HTTP_Response.Data :=
           Stabbypossum_HTTP_Response.Acknowledge
             (Stabbypossum_HTTP_Messages.S301, "", "text/html; charset=utf-8");
      begin
         Stabbypossum_HTTP_Response.Set_Location (Result, Moved_Here);
         return Result;
      end Moved_Response;

      --  What this path actually answers to, and nothing more.  The list
      --  used to name PUT and DELETE everywhere, which is untrue off
      --  /api/ -- they are routed nowhere else -- and it left out PATCH,
      --  which is routed.  Advertising a method that leads nowhere is an
      --  invitation to try the handle: no door is opened by it, but
      --  somebody spends their evening on it and we asked them to.
      function Options_Response return Stabbypossum_HTTP_Response.Data is
         Is_API : constant Boolean :=
           URI'Length >= 5
           and then URI (URI'First .. URI'First + 4) = "/api/";
         Methods : constant String :=
           (if Is_API
            then "OPTIONS, GET, HEAD, POST, PUT, PATCH, DELETE"
            else "OPTIONS, GET, HEAD, POST");
         Result : Stabbypossum_HTTP_Response.Data :=
           Stabbypossum_HTTP_Response.Acknowledge
             (Stabbypossum_HTTP_Messages.S200, "", "text/html; charset=utf-8");
      begin
         Stabbypossum_HTTP_Response.Add_Header (Result, "allow", Methods);
         Stabbypossum_HTTP_Response.Add_Header
           (Result, "access-control-allow-methods", Methods);
         return Result;
      end Options_Response;

      function Not_Found_Response return Stabbypossum_HTTP_Response.Data is
      begin
         return Stabbypossum_HTTP_Response.Acknowledge
           (Stabbypossum_HTTP_Messages.S404,
            "<h1>404 Not Found (stabbypossum)</h1>",
            "text/html; charset=utf-8");
      end Not_Found_Response;

      function Bad_Request_Response return Stabbypossum_HTTP_Response.Data is
      begin
         return Stabbypossum_HTTP_Response.Acknowledge
           (Stabbypossum_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
      end Bad_Request_Response;

      function Internal_Error_Response return Stabbypossum_HTTP_Response.Data is
      begin
         return Stabbypossum_HTTP_Response.Acknowledge
           (Stabbypossum_HTTP_Messages.S500, "internal error" & ASCII.LF, "text/plain");
      end Internal_Error_Response;

      function Remote_Emoji_Asset return Stabbypossum_HTTP_Response.Data is
         Prefix : constant String := "/emoji/";
         Name : constant String :=
           URI (URI'First + Prefix'Length .. URI'Last);
         Dir : constant String :=
           Ada.Directories.Compose
             (To_String (Server_Config.Basedir), "emoji");
      begin
         if not Stabbypossum_Remote_Emoji_Helpers.Is_Remote_Emoji_Cache_Name
           (Name)
         then
            Stabbypossum_Log.Debug_XULF
              (Context => "http.remote_emoji_asset",
               Event   => "asset-rejected",
               Reason  => "invalid-cache-name",
               File    => "src/http/stabbypossum_http.adb",
               Line    => 1,
               Site    => "xulf-9b3bc35d-a379-4bec-a27b-26459632924b",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "read-remote-emoji")
                 & Stabbypossum_Log.Field ("uri", URI)
                 & Stabbypossum_Log.Field ("name", Name)
                 & Stabbypossum_Log.Field ("root", Dir)
                 & Stabbypossum_Log.Field ("accepted", "false")
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uri,name,root,accepted,retry");
            return Stabbypossum_HTTP_Response.Acknowledge
              (Stabbypossum_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
         end if;

         declare
            Path : constant String := Ada.Directories.Compose (Dir, Name);
            --  Sent from disk by the HTTP layer, never read here (see
            --  Stabbypossum_HTTP_Response.File_Body).
            Size : constant Natural :=
              (if Stabbypossum_FS.Exists_Under (Dir, Path)
               then Stabbypossum_FS.Served_Size (Path)
               else 0);
            Media_Type : constant String :=
              Stabbypossum_String_Helpers.Media_Type_By_Ext (Path);
         begin
            if Size = 0 then
               Stabbypossum_Log.Debug_XULF
                 (Context => "http.remote_emoji_asset",
                  Event   => "asset-rejected",
                  Reason  => "file-not-found-or-empty-under-emoji-root",
                  File    => "src/http/stabbypossum_http.adb",
                  Line    => 1,
                  Site    => "xulf-a966119d-8740-413c-b3d5-a020173d0fe0",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "read-remote-emoji")
                    & Stabbypossum_Log.Field ("uri", URI)
                    & Stabbypossum_Log.Field ("name", Name)
                    & Stabbypossum_Log.Field ("root", Dir)
                    & Stabbypossum_Log.Field ("file-path", Path)
                    & Stabbypossum_Log.Field ("accepted", "false")
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uri,name,root,file-path,accepted,retry");
               return Stabbypossum_HTTP_Response.Acknowledge
                 (Stabbypossum_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
            end if;

            Stabbypossum_Log.Debug_XULF
              (Context => "http.remote_emoji_asset",
               Event   => "asset-ready",
               Reason  => "file-read-under-emoji-root",
               File    => "src/http/stabbypossum_http.adb",
               Line    => 1,
               Site    => "xulf-55de645d-50a3-43bd-af1f-cfe466682b17",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "read-remote-emoji")
                 & Stabbypossum_Log.Field ("uri", URI)
                 & Stabbypossum_Log.Field ("name", Name)
                 & Stabbypossum_Log.Field ("root", Dir)
                 & Stabbypossum_Log.Field ("file-path", Path)
                 & Stabbypossum_Log.Field ("content-type", Media_Type)
                 & Stabbypossum_Log.Field ("response-bytes", Size)
                 & Stabbypossum_Log.Field ("accepted", "true")
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uri,name,root,file-path,content-type,"
                 & "response-bytes,accepted,retry");
            return Stabbypossum_HTTP_Response.Build_File (Media_Type, Path, Size);
         end;
      end Remote_Emoji_Asset;

      function JSON_String (Value : String) return String is
         Result : Unbounded_String := To_Unbounded_String ("""");
      begin
         for Ch of Value loop
            case Ch is
               when '"' =>
                  Append (Result, "\""");
               when '\' =>
                  Append (Result, "\\");
               when ASCII.BS =>
                  Append (Result, "\b");
               when ASCII.FF =>
                  Append (Result, "\f");
               when ASCII.LF =>
                  Append (Result, "\n");
               when ASCII.CR =>
                  Append (Result, "\r");
               when ASCII.HT =>
                  Append (Result, "\t");
               when others =>
                  Append (Result, Ch);
            end case;
         end loop;

         Append (Result, """");
         return To_String (Result);
      end JSON_String;

      procedure NodeInfo_Usage
        (Users_Total       : out Natural;
         Active_Month      : out Natural;
         Active_Halfyear   : out Natural;
         Local_Posts       : out Natural)
      is
         User_Metrics : constant Stabbypossum_Mental_Health.NodeInfo_User_Metrics :=
           Stabbypossum_Mental_Health.Visible_NodeInfo_User_Metrics
             (Viewer_UID           => "",
              Real_Total           => 0,
              Real_Active_Month    => 0,
              Real_Active_Halfyear => 0);
         Post_Metrics : constant Stabbypossum_Mental_Health.NodeInfo_Post_Metrics :=
           Stabbypossum_Mental_Health.Visible_NodeInfo_Post_Metrics
             (Viewer_UID   => "",
              Real_Count   => 0,
              Instance_Key => To_String (Server_Config.Host));
      begin
         Users_Total := User_Metrics.Total;
         Active_Month := User_Metrics.Active_Month;
         Active_Halfyear := User_Metrics.Active_Halfyear;
         Local_Posts := Post_Metrics.Total_Count;

         Stabbypossum_Log.Debug_XULF
           (Context => "http.nodeinfo",
            Event   => "usage-rendered",
            Reason  => "anonymous-synthetic-instance-metrics",
            File    => "src/http/stabbypossum_http.adb",
            Line    => 1,
            Site    => "xulf-4bb2bb12-59a8-4e9c-bfe7-8e31561d014c",
            Extra   =>
              Stabbypossum_Log.Field ("viewer_uid", "n/a")
              & Stabbypossum_Log.Field ("metric_visibility", "synthetic")
              & Stabbypossum_Log.Field ("users_total", Users_Total)
              & Stabbypossum_Log.Field ("active_month", Active_Month)
              & Stabbypossum_Log.Field ("active_halfyear", Active_Halfyear)
              & Stabbypossum_Log.Field ("local_posts", Local_Posts)
              & Stabbypossum_Log.Field
                  ("daily_posts", Post_Metrics.Daily_Count),
            Required_Fields =>
              "viewer_uid,metric_visibility,users_total,active_month,"
              & "active_halfyear,local_posts,daily_posts");
      end NodeInfo_Usage;

      function NodeInfo_Discovery return Stabbypossum_HTTP_Response.Data is
         Baseurl : constant String := To_String (Server_Config.Baseurl);
         --  FEP-2677: where the instance's own Application is.
         Application : constant String :=
           Stabbypossum_Actor.Application_URL (Server_Config);
      begin
         return Stabbypossum_HTTP_Response.Build
           ("application/json; charset=utf-8",
            "{""links"":["
            & "{""rel"":""http://nodeinfo.diaspora.software/ns/schema/2.0"","
            & """href"":""" & Baseurl & "/nodeinfo_2_0""},"
            & "{""rel"":""http://nodeinfo.diaspora.software/ns/schema/2.1"","
            & """href"":""" & Baseurl & "/nodeinfo_2_1""}"
            & (if Application = "" then ""
               else ",{""rel"":"
                    & """https://www.w3.org/ns/activitystreams#Application"","
                    & """href"":""" & Application & """}")
            & "]}");
      end NodeInfo_Discovery;

      function Host_Meta return Stabbypossum_HTTP_Response.Data is
         Host : constant String := To_String (Server_Config.Host);
      begin
         return Stabbypossum_HTTP_Response.Build
           ("application/xrd+xml",
            "<?xml version=""1.0"" encoding=""UTF-8""?>" & ASCII.LF
            & "<XRD>"
            & "<Link rel=""lrdd"" type=""application/xrd+xml"""
            & " template=""https://"
            & Host
            & "/.well-known/webfinger?resource={uri}""/>"
            & "</XRD>");
      end Host_Meta;

      --  The staff, as FEP-0151 names them: the administrator's actor.
      function Staff return String is
         Admin : constant String := To_String (Server_Config.Admin_Account);
      begin
         if Admin = "" then
            return "";
         end if;
         return ",""staffAccounts"":["
           & JSON_String (To_String (Server_Config.Baseurl) & "/" & Admin)
           & "]";
      end Staff;

      --  Registrations are open: whoever wants an account writes to the
      --  administrator, at the address the landing page already shows.
      function Maintainer return String is
         Email : constant String :=
           To_String
             (Stabbypossum_Server_Config.Load_Public_Profile
                (Server_Config).Admin_Email);
      begin
         if not Stabbypossum_Form_Helpers.Is_Email_Safe (Email) then
            return "";
         end if;
         return ",""maintainer"":{""name"":"
           & JSON_String (To_String (Server_Config.Admin_Account))
           & ",""email"":" & JSON_String (Email) & "}";
      exception
         when others =>
            return "";
      end Maintainer;

      function NodeInfo_2_0 return Stabbypossum_HTTP_Response.Data is
         Baseurl : constant String := To_String (Server_Config.Baseurl);
         Users_Total : Natural;
         Active_Month : Natural;
         Active_Halfyear : Natural;
         Local_Posts : Natural;
      begin
         NodeInfo_Usage
           (Users_Total, Active_Month, Active_Halfyear, Local_Posts);
         return Stabbypossum_HTTP_Response.Build
           ("application/json; charset=utf-8",
            "{""version"":""2.0"","
            & """software"":{""name"":"""
            & Stabbypossum_Version.NodeInfo_Product_Name
            & """,""version"":"""
            & Stabbypossum_Version.Full_Version
            & """},"
            & """protocols"":[""activitypub""],"
            --  The Feeds panel follows RSS and Atom sources; nothing is
            --  published to another service.
            & """services"":{""outbound"":[],"
            & """inbound"":[""atom1.0"",""rss2.0""]},"
            & """usage"":{""users"":{""total"":"
            & Natural'Image (Users_Total)
            & ",""activeMonth"":"
            & Natural'Image (Active_Month)
            & ",""activeHalfyear"":"
            & Natural'Image (Active_Halfyear)
            & "},""localPosts"":"
            & Natural'Image (Local_Posts)
            & "},"
            & """openRegistrations"":true,"
            & """metadata"":{""nodeDescription"":"
            & JSON_String (To_String (Server_Config.Short_Description))
            & ",""nodeName"":"
            & JSON_String (To_String (Server_Config.Title))
            & ",""baseURL"":" & JSON_String (Baseurl)
            & Staff & ",""federation"":{""enabled"":true}"
            --  What the software does, in the shape Pleroma and Akkoma
            --  give it; only what is there.
            & ",""features"":[""mastodon_api"",""groups"","
            & """remote_policy_flags"",""markdown"",""polls"",""editing""]"
            & Maintainer & "}}");
      end NodeInfo_2_0;

      function NodeInfo_2_1 return Stabbypossum_HTTP_Response.Data is
         Baseurl : constant String := To_String (Server_Config.Baseurl);
         Users_Total : Natural;
         Active_Month : Natural;
         Active_Halfyear : Natural;
         Local_Posts : Natural;
      begin
         NodeInfo_Usage
           (Users_Total, Active_Month, Active_Halfyear, Local_Posts);
         return Stabbypossum_HTTP_Response.Build
           ("application/json; charset=utf-8",
            "{""version"":""2.1"","
            & """software"":{""name"":"""
            & Stabbypossum_Version.NodeInfo_Product_Name
            & """,""version"":"""
            & Stabbypossum_Version.Full_Version
            & """,""repository"":"""
            & Stabbypossum_Version.Repository
            & """,""homepage"":"""
            & Stabbypossum_Version.Repository
            & """},"
            & """protocols"":[""activitypub""],"
            --  The Feeds panel follows RSS and Atom sources; nothing is
            --  published to another service.
            & """services"":{""outbound"":[],"
            & """inbound"":[""atom1.0"",""rss2.0""]},"
            & """usage"":{""users"":{""total"":"
            & Natural'Image (Users_Total)
            & ",""activeMonth"":"
            & Natural'Image (Active_Month)
            & ",""activeHalfyear"":"
            & Natural'Image (Active_Halfyear)
            & "},""localPosts"":"
            & Natural'Image (Local_Posts)
            & "},"
            & """openRegistrations"":true,"
            & """metadata"":{""nodeDescription"":"
            & JSON_String (To_String (Server_Config.Short_Description))
            & ",""nodeName"":"
            & JSON_String (To_String (Server_Config.Title))
            & ",""baseURL"":" & JSON_String (Baseurl)
            & Staff & ",""federation"":{""enabled"":true}"
            --  What the software does, in the shape Pleroma and Akkoma
            --  give it; only what is there.
            & ",""features"":[""mastodon_api"",""groups"","
            & """remote_policy_flags"",""markdown"",""polls"",""editing""]"
            & Maintainer & "}}");
      end NodeInfo_2_1;

      function Finalize_Response
        (Response : Stabbypossum_HTTP_Response.Data) return Stabbypossum_HTTP_Response.Data
      is
         Result : Stabbypossum_HTTP_Response.Data := Response;
         --  The OAuth login page sets its own, naming the app's
         --  redirect_uri.
         Page_Policy : constant String :=
           Stabbypossum_HTTP_Response.Header
             (Response, "Content-Security-Policy");

         procedure Add_Config_Header
           (Name  : String;
            Value : Stabbypossum_JSON.Value)
         is
         begin
            if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
               Stabbypossum_HTTP_Response.Update_Header
                 (Result, Name, Stabbypossum_JSON.As_String (Value));
            end if;
         end Add_Config_Header;
      begin
         Stabbypossum_HTTP_Response.Add_Header (Result, "x-creator", "stabbypossum");
         Stabbypossum_Rate_Limit.Add_Security_Headers (Result, Server_Config);
         if Stabbypossum_JSON.Kind (Server_Config.HTTP_Headers) =
           Stabbypossum_JSON.Object_Value
         then
            Stabbypossum_JSON.Iterate
              (Server_Config.HTTP_Headers, Add_Config_Header'Access);
         end if;
         --  Open to everyone on purpose for the federation and client
         --  APIs, which are public reads.  There is no
         --  allow-credentials, so a browser never attaches the session
         --  cookie to a cross-origin read and a page elsewhere learns
         --  only what any anonymous caller could already fetch.  What it
         --  does change is that such a page can read it from inside the
         --  victim's network, so the admin surface is left out of it.
         if not Stabbypossum_String_Helpers.Starts_With (URI, "/api/v1/admin")
           and then not Stabbypossum_String_Helpers.Starts_With (URI, "/admin")
         then
            Stabbypossum_HTTP_Response.Add_Header
              (Result, "access-control-allow-origin", "*");
            Stabbypossum_HTTP_Response.Add_Header
              (Result, "access-control-allow-headers", "*");
         end if;
         Stabbypossum_HTTP_Response.Add_Header
           (Result, "access-control-expose-headers", "Link");
         Stabbypossum_HTTP_Response.Update_Header
           (Result, "X-Content-Type-Options", "nosniff");
         Stabbypossum_HTTP_Response.Update_Header
           (Result, "Referrer-Policy", "strict-origin-when-cross-origin");
         Stabbypossum_HTTP_Response.Update_Header
           (Result, "Permissions-Policy", Permissions_Policy);
         Stabbypossum_HTTP_Response.Update_Header
           (Result,
            "Content-Security-Policy",
            (if Stabbypossum_HTTP_Helpers.Is_Admin_UI_URI (URI) then
                Admin_Content_Security_Policy
             elsif Page_Policy /= "" then
                Page_Policy
             else
                Public_Content_Security_Policy));

         if Server_Config.Debug then
            declare
               Code : constant Stabbypossum_HTTP_Messages.Status_Code :=
                 Stabbypossum_HTTP_Response.Status_Code (Result);
            begin
               if Code in Stabbypossum_HTTP_Messages.Client_Error
                 or else Code in Stabbypossum_HTTP_Messages.Server_Error
               then
                  Stabbypossum_Log.Debug_XULF
                    (Context => "http.response",
                     Event   => "error-status",
                     Reason  => "non-2xx-response",
                     File    => "src/http/stabbypossum_http.adb",
                     Line    => 351,
                     Site    => "xulf-cc2a574f-1d49-4a0c-91eb-4b0e0d9d8c5d",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("method", Stabbypossum_HTTP_Request.Method (Request))
                       & Stabbypossum_Log.Field ("uri", URI)
                       & Stabbypossum_Log.Field
                         ("status", Stabbypossum_HTTP_Messages.Image (Code)),
                     Required_Fields => "method,uri,status");
               end if;
            end;
         end if;

         --  Measured before compression: the page as it was built, not
         --  the bytes sent -- Traefik asks for gzip on every request, and
         --  1.5 MB of JSON went out as 90 KB, under the threshold.
         declare
            use type Stabbypossum_HTTP_Response.Data_Mode;
            Query : constant Natural := Ada.Strings.Fixed.Index (URI, "?");
         begin
            if Stabbypossum_HTTP_Response.Mode (Result) =
                 Stabbypossum_HTTP_Response.Message
            then
               Stabbypossum_SS_Watch.Note_Response
                 ("http " & Stabbypossum_HTTP_Request.Method (Request) & " "
                  & (if Query = 0 then URI else URI (URI'First .. Query - 1)),
                  Stabbypossum_HTTP_Response.Content_Length (Result));
            end if;
         end;
         return Stabbypossum_HTTP_Compression.Finalize (Request, Result);
      end Finalize_Response;

      function Too_Many_Requests_Response return Stabbypossum_HTTP_Response.Data is
         Result : Stabbypossum_HTTP_Response.Data :=
           Stabbypossum_HTTP_Response.Acknowledge
             (Stabbypossum_HTTP_Messages.S429, "too many requests" & ASCII.LF, "text/plain");
      begin
         Stabbypossum_HTTP_Response.Update_Header (Result, "Retry-After", "1");
         return Result;
      end Too_Many_Requests_Response;

      function Dispatch return Stabbypossum_HTTP_Response.Data is
      begin
      --  A path we refuse is the client's mistake, a scanner or a crawler
      --  following hrefs out of raw JSON, answered with a 404: not ours.
      if not Stabbypossum_HTTP_Helpers.Is_Canonical_Request_URI (URI) then
         Stabbypossum_Log.Warn_XULF
           (Context => "http.guard",
            Event   => "deny",
            Reason  => "invalid-path",
            File    => "src/http/stabbypossum_http.adb",
            Line    => 348,
            Site    => "xulf-5bac3f3e-9ebd-4008-a81d-6b2c35151301",
            Extra   =>
              Stabbypossum_Log.Field ("method", Stabbypossum_HTTP_Request.Method (Request))
              & Stabbypossum_Log.Field ("uri", URI));
         return Finalize_Response (Not_Found_Response);
      end if;

      if Method /= Stabbypossum_HTTP_Request.POST
        and then URI'Length >= 7
        and then URI (URI'First .. URI'First + 6) = "/users/"
      then
         return Finalize_Response (Users_Redirect);
      end if;

      if Method = Stabbypossum_HTTP_Request.OPTIONS then
         return Finalize_Response (Options_Response);
      end if;

      if Method = Stabbypossum_HTTP_Request.POST then
         if (URI'Length >= 5
             and then URI (URI'First .. URI'First + 4) = "/api/")
           or else
             (URI'Length >= 7
              and then URI (URI'First .. URI'First + 6) = "/oauth/")
         then
            return Finalize_Response
              (Stabbypossum_MastoAPI.Handle_Post (Request, Server_Config));
         end if;

         return Finalize_Response
           (Stabbypossum_ActivityPub.Handle_Post (Request, Server_Config));
      end if;

      if Method = Stabbypossum_HTTP_Request.PUT then
         if URI'Length >= 5
           and then URI (URI'First .. URI'First + 4) = "/api/"
         then
            return Finalize_Response
              (Stabbypossum_MastoAPI.Handle_Put (Request, Server_Config));
         end if;

         return Finalize_Response (Not_Found_Response);
      end if;

      if Method = Stabbypossum_HTTP_Request.DELETE then
         if URI'Length >= 5
           and then URI (URI'First .. URI'First + 4) = "/api/"
         then
            return Finalize_Response
              (Stabbypossum_MastoAPI.Handle_Delete (Request, Server_Config));
         end if;

         return Finalize_Response (Not_Found_Response);
      end if;

      if Method = Stabbypossum_HTTP_Request.EXTENSION_METHOD
        and then Stabbypossum_HTTP_Request.Method (Request) = "PATCH"
      then
         if URI'Length >= 5
           and then URI (URI'First .. URI'First + 4) = "/api/"
         then
            return Finalize_Response
              (Stabbypossum_MastoAPI.Handle_Patch (Request, Server_Config));
         end if;

         return Finalize_Response (Not_Found_Response);
      end if;

      if Method /= Stabbypossum_HTTP_Request.GET and then Method /= Stabbypossum_HTTP_Request.HEAD then
         return Finalize_Response (Not_Found_Response);
      end if;

      if URI = "/.well-known/webfinger" then
         return Finalize_Response
           (Stabbypossum_Webfinger.Handle (Request, Server_Config));
      elsif URI = "/.well-known/nodeinfo" then
         return Finalize_Response (NodeInfo_Discovery);
      elsif URI = "/.well-known/host-meta" then
         return Finalize_Response (Host_Meta);
      elsif URI = "/nodeinfo_2_0" then
         return Finalize_Response (NodeInfo_2_0);
      elsif URI = "/nodeinfo_2_1" then
         return Finalize_Response (NodeInfo_2_1);
      elsif Moved_Here /= "" then
         return Finalize_Response (Moved_Response);
      elsif URI'Length >= 8
        and then
          (URI (URI'First .. URI'First + 7) = "/api/v1/"
           or else URI (URI'First .. URI'First + 7) = "/api/v2/")
      then
         return Finalize_Response
           (Stabbypossum_MastoAPI.Handle_Get (Request, Server_Config));
      elsif URI'Length >= 7
        and then URI (URI'First .. URI'First + 6) = "/oauth/"
      then
         return Finalize_Response
           (Stabbypossum_MastoAPI.Handle_Get (Request, Server_Config));
      elsif URI'Length >= 20
        and then URI (URI'First .. URI'First + 19) = "/static/semantic-ui/"
      then
         return Finalize_Response (Stabbypossum_UI.Static_Asset (Request));
      elsif URI'Length >= 21
        and then URI (URI'First .. URI'First + 20) = "/static/stabbypossum/"
      then
         return Finalize_Response (Stabbypossum_UI.Static_Asset (Request));
      elsif URI'Length >= 8
        and then URI (URI'First .. URI'First + 6) = "/emoji/"
      then
         return Finalize_Response (Remote_Emoji_Asset);
      elsif URI = "/health" then
         return Finalize_Response
           (Stabbypossum_HTTP_Response.Build
              ("application/json",
               "{""status"":""ok"",""service"":""stabbypossum""}"));
      elsif URI = "/authorize_interaction" then
         return Finalize_Response
           (Stabbypossum_UI.Authorize_Interaction_Page (Request, Server_Config));
      elsif (URI = "/actor" or else URI = "/actor/outbox")
        and then Stabbypossum_Actor.Application_URL (Server_Config) /= ""
      then
         return Finalize_Response
           (Stabbypossum_HTTP_Response.Build
              ("application/activity+json",
               (if URI = "/actor"
                then Stabbypossum_Actor.Application_JSON (Server_Config)
                else Stabbypossum_Actor.Application_Outbox_JSON
                       (Server_Config))));
      elsif URI = "/leave" then
         return Finalize_Response
           (Stabbypossum_UI.Leave_Page (Request, Server_Config));
      elsif URI = "/share" then
         return Finalize_Response
           (Stabbypossum_UI.Share_Page (Request, Server_Config));
      elsif URI = "/auth-int-bridge" then
         return Finalize_Response
           (Stabbypossum_UI.Auth_Interaction_Bridge (Request, Server_Config));
      elsif URI = "/" then
         return Finalize_Response
           (Stabbypossum_UI.Greeting_Page (Request, Server_Config));
      else
         return Finalize_Response
           (Stabbypossum_ActivityPub.Handle_Get (Request, Server_Config));
      end if;
      end Dispatch;
   begin
      --  This task serves HTTP: a publication it makes waits on the
      --  journal on HTTP's budget (doc/spool-memory.md).  Task-local.
      Stabbypossum_Spool_IO.V2.Set_HTTP_Task;
      -- The strict-shape gate runs first, before ANY logging of raw
      -- request data (method/URI/headers can be attacker-controlled and
      -- unbounded in length until this check runs) and before the
      -- exemption/gate logic below: a malformed request or a bogus
      -- protocol-upgrade attempt is rejected regardless of which URI it
      -- targets, S2S included. One proven decision function
      -- (Stabbypossum_HTTP_Strict_Helpers.Classify) is the single source of
      -- truth for the verdict; this case statement only maps that
      -- verdict to a response, it does not re-derive it.
      case Stabbypossum_HTTP_Strict.Gate_Decision (Request) is
         when Stabbypossum_HTTP_Strict_Helpers.Reject_Malformed =>
            Stabbypossum_Log.Error_XULF
              (Context => "http.strict",
               Event   => "deny",
               Reason  => "request-not-accepted",
               File    => "src/http/stabbypossum_http.adb",
               Line    => 601,
               Site    => "xulf-be17ca29-65de-429c-8f55-58288748a129",
               Extra   =>
                 Stabbypossum_Log.Field ("method", Stabbypossum_HTTP_Request.Method (Request))
                 & Stabbypossum_Log.Field ("uri", URI));
            return Finalize_Response (Bad_Request_Response);
         when Stabbypossum_HTTP_Strict_Helpers.Reject_Websocket =>
            Stabbypossum_Log.Error_XULF
              (Context => "http.strict",
               Event   => "deny",
               Reason  => "websocket-not-implemented",
               File    => "src/http/stabbypossum_http.adb",
               Line    => 615,
               Site    => "xulf-b76f8e29-25b3-467c-a7c5-d38015b61368",
               Extra   =>
                 Stabbypossum_Log.Field ("method", Stabbypossum_HTTP_Request.Method (Request))
                 & Stabbypossum_Log.Field ("uri", URI));
            return Finalize_Response (Bad_Request_Response);
         when Stabbypossum_HTTP_Strict_Helpers.Accept_Request =>
            null;
      end case;

      Stabbypossum_Log.Debug_XULF
        (Context => "http.request",
         Event   => "received",
         Reason  => "request-dispatch",
         File    => "src/http/stabbypossum_http.adb",
         Line    => 345,
         Site    => "xulf-6f93b263-3edf-4201-b8bd-2833b5032edb",
         Extra   =>
           Stabbypossum_Log.Field ("method", Stabbypossum_HTTP_Request.Method (Request))
           & Stabbypossum_Log.Field ("uri", URI)
           & Stabbypossum_Log.Field ("request-path", Stabbypossum_HTTP_Request.URI (Request))
           & Stabbypossum_Log.Field ("query", "n/a"),
         Required_Fields => "method,uri,request-path,query");

      --  The temporary HMAC guard cookie and its conservative password-
      --  attempt budget are owned by Stabbypossum_Rate_Limit and remain
      --  independent of congestion control. Only an already-authenticated
      --  Mastodon-compatible C2S API request enters this window. Public
      --  pages, OAuth/login, protocol discovery and signed ActivityPub S2S
      --  traffic never compete with the browser/API client for its slots.
      if not Stabbypossum_C2S_Congestion_Helpers.Is_C2S_API_URI (URI) then
         return Dispatch;
      end if;

      declare
         Start : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
         UID : constant String :=
           Stabbypossum_Request_Auth.Existing_Credential_UID
             (Request, Server_Config);
      begin
         if not Stabbypossum_Authentication_Helpers.Is_Authenticated (UID) then
            return Dispatch;
         end if;

         declare
            Acquired : Boolean := False;
            Snapshot : Stabbypossum_C2S_Congestion.Window_Snapshot;

            function Elapsed_Micros return Positive is
               Span : constant Ada.Real_Time.Time_Span :=
                 Ada.Real_Time.Clock - Start;
               Micros : constant Long_Long_Integer :=
                 Long_Long_Integer (Ada.Real_Time.To_Duration (Span) * 1_000_000);
            begin
               if Micros < 1 then
                  return 1;
               elsif Micros > Long_Long_Integer (Positive'Last) then
                  return Positive'Last;
               end if;
               return Positive (Micros);
            end Elapsed_Micros;

            procedure Release_And_Log
              (Outcome : String;
               Status  : String)
            is
               Elapsed : constant Positive := Elapsed_Micros;
               Event : Stabbypossum_C2S_Congestion.Window_Event;
            begin
               Stabbypossum_C2S_Congestion.Release
                 (Elapsed, Event, Snapshot);
               Acquired := False;
               Stabbypossum_Log.Debug_XULF
                 (Context => "rate-limit.c2s",
                  Event   => "release",
                  Reason  =>
                    (case Event is
                       when Stabbypossum_C2S_Congestion.Window_Increased =>
                         "congestion-window-increased",
                       when Stabbypossum_C2S_Congestion.Window_Decreased =>
                         "congestion-window-decreased",
                       when Stabbypossum_C2S_Congestion.Window_Stable =>
                         "congestion-window-stable"),
                  File    => "src/http/stabbypossum_http.adb",
                  Line    => 763,
                  Site    => "xulf-cc1e7109-66bb-4cb5-95c7-5a32a4925958",
                  Extra   =>
                    Stabbypossum_Log.Field ("method", Stabbypossum_HTTP_Request.Method (Request))
                    & Stabbypossum_Log.Field ("uri", URI)
                    & Stabbypossum_Log.Field ("uid", UID)
                    & Stabbypossum_Log.Field ("outcome", Outcome)
                    & Stabbypossum_Log.Field ("status", Status)
                    & Stabbypossum_Log.Field ("elapsed-us", Integer (Elapsed))
                    & Stabbypossum_Log.Field
                        ("inflight", Integer (Snapshot.In_Flight))
                    & Stabbypossum_Log.Field
                        ("window", Integer (Snapshot.Window))
                    & Stabbypossum_Log.Field
                        ("srtt-us", Integer (Snapshot.SRTT_Micros))
                    & Stabbypossum_Log.Field
                        ("rttvar-us", Integer (Snapshot.RTTVAR_Micros))
                    & Stabbypossum_Log.Field
                        ("ack-credit", Integer (Snapshot.Ack_Credit))
                    & Stabbypossum_Log.Field
                        ("saturated", Boolean'Image (Snapshot.Was_Saturated)),
                  Required_Fields =>
                    "method,uri,uid,outcome,status,elapsed-us,inflight,window,"
                    & "srtt-us,rttvar-us,ack-credit,saturated");
            end Release_And_Log;
         begin
            Stabbypossum_C2S_Congestion.Try_Acquire (Acquired, Snapshot);
            if not Acquired then
               Stabbypossum_Log.Info_XULF
                 (Context => "rate-limit.c2s",
                  Event   => "reject",
                  Reason  => "congestion-window-full",
                  File    => "src/http/stabbypossum_http.adb",
                  Line    => 803,
                  Site    => "xulf-4b5ead5c-5d56-4eb6-9bc6-23c29ccb2399",
                  Extra   =>
                    Stabbypossum_Log.Field ("method", Stabbypossum_HTTP_Request.Method (Request))
                    & Stabbypossum_Log.Field ("uri", URI)
                    & Stabbypossum_Log.Field ("uid", UID)
                    & Stabbypossum_Log.Field
                        ("inflight", Integer (Snapshot.In_Flight))
                    & Stabbypossum_Log.Field
                        ("window", Integer (Snapshot.Window))
                    & Stabbypossum_Log.Field
                        ("srtt-us", Integer (Snapshot.SRTT_Micros))
                    & Stabbypossum_Log.Field
                        ("rttvar-us", Integer (Snapshot.RTTVAR_Micros))
                    & Stabbypossum_Log.Field
                        ("ack-credit", Integer (Snapshot.Ack_Credit))
                    & Stabbypossum_Log.Field ("retry-after-seconds", 1),
                  Required_Fields =>
                    "method,uri,uid,inflight,window,srtt-us,rttvar-us,"
                    & "ack-credit,retry-after-seconds");
               return Finalize_Response (Too_Many_Requests_Response);
            end if;

            declare
               Result : constant Stabbypossum_HTTP_Response.Data := Dispatch;
            begin
               Release_And_Log
                 ("response",
                  Stabbypossum_HTTP_Messages.Image (Stabbypossum_HTTP_Response.Status_Code (Result)));
               return Result;
            end;
         exception
            when others =>
               if Acquired then
                  Release_And_Log ("exception", "n/a");
               end if;
               raise;
         end;
      end;
   exception
      when E : others =>
         -- AWS offers no config-level way to suppress its own default
         -- error page, which discloses the raw exception message and a
         -- stack trace (binary addresses) to the client. Anything
         -- unhandled reaching here is logged with small, fixed,
         -- non-attacker-controlled content only (exception name, not the
         -- message, which may embed attacker-supplied data) and answered
         -- with a generic 500 that reveals nothing internal.
         Stabbypossum_Log.Error_XULF
           (Context => "http.callback",
            Event   => "unhandled-exception",
            Reason  => "internal-error",
            File    => "src/http/stabbypossum_http.adb",
            Line    => 685,
            Site    => "xulf-2e6a5b0e-3f0e-4b8a-9f0b-3f3b8b2a9c31",
            Extra   =>
              Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (E))
              & Stabbypossum_Log.Field
                ("method", Stabbypossum_HTTP_Request.Method (Request))
              & Stabbypossum_Log.Field
                ("uri", Stabbypossum_HTTP_Request.URI (Request)),
            Required_Fields => "exception,method,uri");
         return Finalize_Response (Internal_Error_Response);
   end Callback;
end Stabbypossum_HTTP;
