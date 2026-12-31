with Ada.Directories;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Strings.Unbounded;
with Ada.Strings.Fixed;
with Dasyure_SS_Watch;

with Dasyure_Actor;
with Dasyure_HTTP_Messages;
with Dasyure_JSON;
with Dasyure_Legacy_Names;

with Dasyure_ActivityPub;
with Dasyure_Authentication_Helpers;
with Dasyure_C2S_Congestion;
with Dasyure_C2S_Congestion_Helpers;
with Dasyure_FS;
with Dasyure_Form_Helpers;
with Dasyure_HTTP_Helpers;
with Dasyure_HTTP_Compression;
with Dasyure_HTTP_Strict;
with Dasyure_HTTP_Strict_Helpers;
with Dasyure_Log;
with Dasyure_Mental_Health;
with Dasyure_MastoAPI;
with Dasyure_Rate_Limit;
with Dasyure_Remote_Emoji_Helpers;
with Dasyure_Request_Auth;
with Dasyure_Spool_IO.V2;
with Dasyure_String_Helpers;
with Dasyure_UI;
with Dasyure_Version;
with Dasyure_Webfinger;

package body Dasyure_HTTP is
   use Ada.Strings.Unbounded;
   use type Ada.Real_Time.Time;
   use type Dasyure_HTTP_Request.Request_Method;
   use type Dasyure_JSON.Value_Kind;

   Public_Content_Security_Policy : constant String :=
     Dasyure_HTTP_Helpers.Public_Content_Security_Policy ("");

   Admin_Content_Security_Policy : constant String :=
     "default-src 'none'; "
     & "script-src 'self'; "
     & "manifest-src 'self'; "
     & "worker-src 'self'; "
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

   Server_Config : Dasyure_Server_Config.Server_Config;

   procedure Initialize (Config : Dasyure_Server_Config.Server_Config) is
   begin
      Server_Config := Config;
   end Initialize;

   function Callback (Request : Dasyure_HTTP_Request.Data) return Dasyure_HTTP_Response.Data is
      URI : constant String := Dasyure_HTTP_Request.URI (Request);
      Method : constant Dasyure_HTTP_Request.Request_Method :=
        Dasyure_HTTP_Request.Method (Request);

      --  The two redirects below give the whole address.  Other servers
      --  follow them, and Hubzilla adds one without a host to the end of
      --  the address it asked for, then asks again, longer each time.
      function Users_Redirect return Dasyure_HTTP_Response.Data is
         Location : constant String :=
           To_String (Server_Config.Baseurl)
           & URI (URI'First + 6 .. URI'Last);
         Result : Dasyure_HTTP_Response.Data :=
           Dasyure_HTTP_Response.Acknowledge
             (Dasyure_HTTP_Messages.S302, "", "text/html; charset=utf-8");
      begin
         Dasyure_HTTP_Response.Set_Location (Result, Location);
         return Result;
      end Users_Redirect;

      --  Where a path an older release published lives now, or "": its
      --  pictures are in posts and profiles stored here and elsewhere,
      --  its login page in bookmarks.
      function Moved_Here return String is
         use Dasyure_Legacy_Names;
         --  Old pages and the generated greeting asked for versioned
         --  assets such as /static/stabbypossum/ui.css?v=...; the query
         --  is not part of the asset's identity here, so it is dropped
         --  before the legacy path is mapped.
         Path : constant String := Dasyure_String_Helpers.Strip_Query (URI);

         function Rest_After (Prefix : String) return String is
         begin
            if Path'Length > Prefix'Length
              and then Path (Path'First .. Path'First + Prefix'Length - 1)
                = Prefix
            then
               return Path (Path'First + Prefix'Length .. Path'Last);
            end if;
            return "";
         end Rest_After;

         Legacy_Rest : constant String :=
           Rest_After (Legacy_Static_Prefix);
         Previous_Rest : constant String :=
           Rest_After (Previous_Static_Prefix);
         Rest : constant String :=
           (if Legacy_Rest /= "" then Legacy_Rest else Previous_Rest);
      begin
         if Path = Legacy_Login_Path or else Path = Previous_Login_Path then
            return "/oauth/dasyure-ui-login";
         elsif Rest = "" then
            return "";
         end if;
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
            then "/static/dasyure/default-icon.png"
            elsif Rest = "default-icon-white.svg"
              or else Rest = "default-icon-black.svg"
            then "/static/dasyure/emblem.png"
            else "/static/dasyure/" & Rest);
      end Moved_Here;

      function Moved_Response return Dasyure_HTTP_Response.Data is
         Result : Dasyure_HTTP_Response.Data :=
           Dasyure_HTTP_Response.Acknowledge
             (Dasyure_HTTP_Messages.S301, "", "text/html; charset=utf-8");
      begin
         Dasyure_HTTP_Response.Set_Location
           (Result, To_String (Server_Config.Baseurl) & Moved_Here);
         return Result;
      end Moved_Response;

      --  What this path actually answers to, and nothing more.  The list
      --  used to name PUT and DELETE everywhere, which is untrue off
      --  /api/ -- they are routed nowhere else -- and it left out PATCH,
      --  which is routed.  Advertising a method that leads nowhere is an
      --  invitation to try the handle: no door is opened by it, but
      --  somebody spends their evening on it and we asked them to.
      function Options_Response return Dasyure_HTTP_Response.Data is
         Is_API : constant Boolean :=
           URI'Length >= 5
           and then URI (URI'First .. URI'First + 4) = "/api/";
         Methods : constant String :=
           (if Is_API
            then "OPTIONS, GET, HEAD, POST, PUT, PATCH, DELETE"
            else "OPTIONS, GET, HEAD, POST");
         Result : Dasyure_HTTP_Response.Data :=
           Dasyure_HTTP_Response.Acknowledge
             (Dasyure_HTTP_Messages.S200, "", "text/html; charset=utf-8");
      begin
         Dasyure_HTTP_Response.Add_Header (Result, "allow", Methods);
         Dasyure_HTTP_Response.Add_Header
           (Result, "access-control-allow-methods", Methods);
         return Result;
      end Options_Response;

      function Not_Found_Response return Dasyure_HTTP_Response.Data is
      begin
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404,
            "<h1>404 Not Found (dasyure)</h1>",
            "text/html; charset=utf-8");
      end Not_Found_Response;

      function Bad_Request_Response return Dasyure_HTTP_Response.Data is
      begin
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
      end Bad_Request_Response;

      function Internal_Error_Response return Dasyure_HTTP_Response.Data is
      begin
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "internal error" & ASCII.LF, "text/plain");
      end Internal_Error_Response;

      function Remote_Emoji_Asset return Dasyure_HTTP_Response.Data is
         Prefix : constant String := "/emoji/";
         Name : constant String :=
           URI (URI'First + Prefix'Length .. URI'Last);
         Dir : constant String :=
           Ada.Directories.Compose
             (To_String (Server_Config.Basedir), "emoji");
      begin
         if not Dasyure_Remote_Emoji_Helpers.Is_Remote_Emoji_Cache_Name
           (Name)
         then
            Dasyure_Log.Debug_XULF
              (Context => "http.remote_emoji_asset",
               Event   => "asset-rejected",
               Reason  => "invalid-cache-name",
               File    => "src/http/dasyure_http.adb",
               Line    => 1,
               Site    => "xulf-9b3bc35d-a379-4bec-a27b-26459632924b",
               Extra   =>
                 Dasyure_Log.Field ("action", "read-remote-emoji")
                 & Dasyure_Log.Field ("uri", URI)
                 & Dasyure_Log.Field ("name", Name)
                 & Dasyure_Log.Field ("root", Dir)
                 & Dasyure_Log.Field ("accepted", "false")
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uri,name,root,accepted,retry");
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
         end if;

         declare
            Path : constant String := Ada.Directories.Compose (Dir, Name);
            --  Sent from disk by the HTTP layer, never read here (see
            --  Dasyure_HTTP_Response.File_Body).
            Size : constant Natural :=
              (if Dasyure_FS.Exists_Under (Dir, Path)
               then Dasyure_FS.Served_Size (Path)
               else 0);
            Media_Type : constant String :=
              Dasyure_String_Helpers.Media_Type_By_Ext (Path);
         begin
            if Size = 0 then
               Dasyure_Log.Debug_XULF
                 (Context => "http.remote_emoji_asset",
                  Event   => "asset-rejected",
                  Reason  => "file-not-found-or-empty-under-emoji-root",
                  File    => "src/http/dasyure_http.adb",
                  Line    => 1,
                  Site    => "xulf-a966119d-8740-413c-b3d5-a020173d0fe0",
                  Extra   =>
                    Dasyure_Log.Field ("action", "read-remote-emoji")
                    & Dasyure_Log.Field ("uri", URI)
                    & Dasyure_Log.Field ("name", Name)
                    & Dasyure_Log.Field ("root", Dir)
                    & Dasyure_Log.Field ("file-path", Path)
                    & Dasyure_Log.Field ("accepted", "false")
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uri,name,root,file-path,accepted,retry");
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
            end if;

            Dasyure_Log.Debug_XULF
              (Context => "http.remote_emoji_asset",
               Event   => "asset-ready",
               Reason  => "file-read-under-emoji-root",
               File    => "src/http/dasyure_http.adb",
               Line    => 1,
               Site    => "xulf-55de645d-50a3-43bd-af1f-cfe466682b17",
               Extra   =>
                 Dasyure_Log.Field ("action", "read-remote-emoji")
                 & Dasyure_Log.Field ("uri", URI)
                 & Dasyure_Log.Field ("name", Name)
                 & Dasyure_Log.Field ("root", Dir)
                 & Dasyure_Log.Field ("file-path", Path)
                 & Dasyure_Log.Field ("content-type", Media_Type)
                 & Dasyure_Log.Field ("response-bytes", Size)
                 & Dasyure_Log.Field ("accepted", "true")
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uri,name,root,file-path,content-type,"
                 & "response-bytes,accepted,retry");
            return Dasyure_HTTP_Response.Build_File (Media_Type, Path, Size);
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
         User_Metrics : constant Dasyure_Mental_Health.NodeInfo_User_Metrics :=
           Dasyure_Mental_Health.Visible_NodeInfo_User_Metrics
             (Viewer_UID           => "",
              Real_Total           => 0,
              Real_Active_Month    => 0,
              Real_Active_Halfyear => 0);
         Post_Metrics : constant Dasyure_Mental_Health.NodeInfo_Post_Metrics :=
           Dasyure_Mental_Health.Visible_NodeInfo_Post_Metrics
             (Viewer_UID   => "",
              Real_Count   => 0,
              Instance_Key => To_String (Server_Config.Host));
      begin
         Users_Total := User_Metrics.Total;
         Active_Month := User_Metrics.Active_Month;
         Active_Halfyear := User_Metrics.Active_Halfyear;
         Local_Posts := Post_Metrics.Total_Count;

         Dasyure_Log.Debug_XULF
           (Context => "http.nodeinfo",
            Event   => "usage-rendered",
            Reason  => "anonymous-synthetic-instance-metrics",
            File    => "src/http/dasyure_http.adb",
            Line    => 1,
            Site    => "xulf-4bb2bb12-59a8-4e9c-bfe7-8e31561d014c",
            Extra   =>
              Dasyure_Log.Field ("viewer_uid", "n/a")
              & Dasyure_Log.Field ("metric_visibility", "synthetic")
              & Dasyure_Log.Field ("users_total", Users_Total)
              & Dasyure_Log.Field ("active_month", Active_Month)
              & Dasyure_Log.Field ("active_halfyear", Active_Halfyear)
              & Dasyure_Log.Field ("local_posts", Local_Posts)
              & Dasyure_Log.Field
                  ("daily_posts", Post_Metrics.Daily_Count),
            Required_Fields =>
              "viewer_uid,metric_visibility,users_total,active_month,"
              & "active_halfyear,local_posts,daily_posts");
      end NodeInfo_Usage;

      function NodeInfo_Discovery return Dasyure_HTTP_Response.Data is
         Baseurl : constant String := To_String (Server_Config.Baseurl);
         --  FEP-2677: where the instance's own Application is.
         Application : constant String :=
           Dasyure_Actor.Application_URL (Server_Config);
      begin
         return Dasyure_HTTP_Response.Build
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

      function Host_Meta return Dasyure_HTTP_Response.Data is
         Host : constant String := To_String (Server_Config.Host);
      begin
         return Dasyure_HTTP_Response.Build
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
             (Dasyure_Server_Config.Load_Public_Profile
                (Server_Config).Admin_Email);
      begin
         if not Dasyure_Form_Helpers.Is_Email_Safe (Email) then
            return "";
         end if;
         return ",""maintainer"":{""name"":"
           & JSON_String (To_String (Server_Config.Admin_Account))
           & ",""email"":" & JSON_String (Email) & "}";
      exception
         when others =>
            return "";
      end Maintainer;

      function NodeInfo_2_0 return Dasyure_HTTP_Response.Data is
         Baseurl : constant String := To_String (Server_Config.Baseurl);
         Users_Total : Natural;
         Active_Month : Natural;
         Active_Halfyear : Natural;
         Local_Posts : Natural;
      begin
         NodeInfo_Usage
           (Users_Total, Active_Month, Active_Halfyear, Local_Posts);
         return Dasyure_HTTP_Response.Build
           ("application/json; charset=utf-8",
            "{""version"":""2.0"","
            & """software"":{""name"":"""
            & Dasyure_Version.NodeInfo_Product_Name
            & """,""version"":"""
            & Dasyure_Version.Full_Version
            & """},"
            & """protocols"":[""activitypub""],"
            --  RSS and Atom feeds come in as feed accounts; nothing is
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

      function NodeInfo_2_1 return Dasyure_HTTP_Response.Data is
         Baseurl : constant String := To_String (Server_Config.Baseurl);
         Users_Total : Natural;
         Active_Month : Natural;
         Active_Halfyear : Natural;
         Local_Posts : Natural;
      begin
         NodeInfo_Usage
           (Users_Total, Active_Month, Active_Halfyear, Local_Posts);
         return Dasyure_HTTP_Response.Build
           ("application/json; charset=utf-8",
            "{""version"":""2.1"","
            & """software"":{""name"":"""
            & Dasyure_Version.NodeInfo_Product_Name
            & """,""version"":"""
            & Dasyure_Version.Full_Version
            & """,""repository"":"""
            & Dasyure_Version.Repository
            & """,""homepage"":"""
            & Dasyure_Version.Repository
            & """},"
            & """protocols"":[""activitypub""],"
            --  RSS and Atom feeds come in as feed accounts; nothing is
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
        (Response : Dasyure_HTTP_Response.Data) return Dasyure_HTTP_Response.Data
      is
         Result : Dasyure_HTTP_Response.Data := Response;
         --  The OAuth login page sets its own, naming the app's
         --  redirect_uri.
         Page_Policy : constant String :=
           Dasyure_HTTP_Response.Header
             (Response, "Content-Security-Policy");

         procedure Add_Config_Header
           (Name  : String;
            Value : Dasyure_JSON.Value)
         is
         begin
            if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
               Dasyure_HTTP_Response.Update_Header
                 (Result, Name, Dasyure_JSON.As_String (Value));
            end if;
         end Add_Config_Header;
      begin
         Dasyure_HTTP_Response.Add_Header (Result, "x-creator", "dasyure");
         Dasyure_Rate_Limit.Add_Security_Headers (Result, Server_Config);
         if Dasyure_JSON.Kind (Server_Config.HTTP_Headers) =
           Dasyure_JSON.Object_Value
         then
            Dasyure_JSON.Iterate
              (Server_Config.HTTP_Headers, Add_Config_Header'Access);
         end if;
         --  Open to everyone on purpose for the federation and client
         --  APIs, which are public reads.  There is no
         --  allow-credentials, so a browser never attaches the session
         --  cookie to a cross-origin read and a page elsewhere learns
         --  only what any anonymous caller could already fetch.  What it
         --  does change is that such a page can read it from inside the
         --  victim's network, so the admin surface is left out of it.
         if not Dasyure_String_Helpers.Starts_With (URI, "/api/v1/admin")
           and then not Dasyure_String_Helpers.Starts_With (URI, "/admin")
         then
            Dasyure_HTTP_Response.Add_Header
              (Result, "access-control-allow-origin", "*");
            Dasyure_HTTP_Response.Add_Header
              (Result, "access-control-allow-headers", "*");
         end if;
         Dasyure_HTTP_Response.Add_Header
           (Result, "access-control-expose-headers", "Link");
         Dasyure_HTTP_Response.Update_Header
           (Result, "X-Content-Type-Options", "nosniff");
         Dasyure_HTTP_Response.Update_Header
           (Result, "Referrer-Policy", "strict-origin-when-cross-origin");
         Dasyure_HTTP_Response.Update_Header
           (Result, "Permissions-Policy", Permissions_Policy);
         Dasyure_HTTP_Response.Update_Header
           (Result,
            "Content-Security-Policy",
            (if Dasyure_HTTP_Helpers.Is_Admin_UI_URI (URI) then
                Admin_Content_Security_Policy
             elsif Page_Policy /= "" then
                Page_Policy
             else
                Public_Content_Security_Policy));

         if Server_Config.Debug then
            declare
               Code : constant Dasyure_HTTP_Messages.Status_Code :=
                 Dasyure_HTTP_Response.Status_Code (Result);
            begin
               if Code in Dasyure_HTTP_Messages.Client_Error
                 or else Code in Dasyure_HTTP_Messages.Server_Error
               then
                  Dasyure_Log.Debug_XULF
                    (Context => "http.response",
                     Event   => "error-status",
                     Reason  => "non-2xx-response",
                     File    => "src/http/dasyure_http.adb",
                     Line    => 351,
                     Site    => "xulf-cc2a574f-1d49-4a0c-91eb-4b0e0d9d8c5d",
                     Extra   =>
                       Dasyure_Log.Field
                         ("method", Dasyure_HTTP_Request.Method (Request))
                       & Dasyure_Log.Field ("uri", URI)
                       & Dasyure_Log.Field
                         ("status", Dasyure_HTTP_Messages.Image (Code)),
                     Required_Fields => "method,uri,status");
               end if;
            end;
         end if;

         --  Measured before compression: the page as it was built, not
         --  the bytes sent -- Traefik asks for gzip on every request, and
         --  1.5 MB of JSON went out as 90 KB, under the threshold.
         declare
            use type Dasyure_HTTP_Response.Data_Mode;
            Query : constant Natural := Ada.Strings.Fixed.Index (URI, "?");
         begin
            if Dasyure_HTTP_Response.Mode (Result) =
                 Dasyure_HTTP_Response.Message
            then
               Dasyure_SS_Watch.Note_Response
                 ("http " & Dasyure_HTTP_Request.Method (Request) & " "
                  & (if Query = 0 then URI else URI (URI'First .. Query - 1)),
                  Dasyure_HTTP_Response.Content_Length (Result));
            end if;
         end;
         return Dasyure_HTTP_Compression.Finalize (Request, Result);
      end Finalize_Response;

      function Too_Many_Requests_Response return Dasyure_HTTP_Response.Data is
         Result : Dasyure_HTTP_Response.Data :=
           Dasyure_HTTP_Response.Acknowledge
             (Dasyure_HTTP_Messages.S429, "too many requests" & ASCII.LF, "text/plain");
      begin
         Dasyure_HTTP_Response.Update_Header (Result, "Retry-After", "1");
         return Result;
      end Too_Many_Requests_Response;

      function Dispatch return Dasyure_HTTP_Response.Data is
      begin
      --  A path we refuse is the client's mistake, a scanner or a crawler
      --  following hrefs out of raw JSON, answered with a 404: not ours.
      if not Dasyure_HTTP_Helpers.Is_Canonical_Request_URI (URI) then
         Dasyure_Log.Warn_XULF
           (Context => "http.guard",
            Event   => "deny",
            Reason  => "invalid-path",
            File    => "src/http/dasyure_http.adb",
            Line    => 348,
            Site    => "xulf-5bac3f3e-9ebd-4008-a81d-6b2c35151301",
            Extra   =>
              Dasyure_Log.Field ("method", Dasyure_HTTP_Request.Method (Request))
              & Dasyure_Log.Field ("uri", URI));
         return Finalize_Response (Not_Found_Response);
      end if;

      if Method /= Dasyure_HTTP_Request.POST
        and then URI'Length >= 7
        and then URI (URI'First .. URI'First + 6) = "/users/"
      then
         return Finalize_Response (Users_Redirect);
      end if;

      if Method = Dasyure_HTTP_Request.OPTIONS then
         return Finalize_Response (Options_Response);
      end if;

      if Method = Dasyure_HTTP_Request.POST then
         if (URI'Length >= 5
             and then URI (URI'First .. URI'First + 4) = "/api/")
           or else
             (URI'Length >= 7
              and then URI (URI'First .. URI'First + 6) = "/oauth/")
         then
            return Finalize_Response
              (Dasyure_MastoAPI.Handle_Post (Request, Server_Config));
         end if;

         return Finalize_Response
           (Dasyure_ActivityPub.Handle_Post (Request, Server_Config));
      end if;

      if Method = Dasyure_HTTP_Request.PUT then
         if URI'Length >= 5
           and then URI (URI'First .. URI'First + 4) = "/api/"
         then
            return Finalize_Response
              (Dasyure_MastoAPI.Handle_Put (Request, Server_Config));
         end if;

         return Finalize_Response (Not_Found_Response);
      end if;

      if Method = Dasyure_HTTP_Request.DELETE then
         if URI'Length >= 5
           and then URI (URI'First .. URI'First + 4) = "/api/"
         then
            return Finalize_Response
              (Dasyure_MastoAPI.Handle_Delete (Request, Server_Config));
         end if;

         return Finalize_Response (Not_Found_Response);
      end if;

      if Method = Dasyure_HTTP_Request.EXTENSION_METHOD
        and then Dasyure_HTTP_Request.Method (Request) = "PATCH"
      then
         if URI'Length >= 5
           and then URI (URI'First .. URI'First + 4) = "/api/"
         then
            return Finalize_Response
              (Dasyure_MastoAPI.Handle_Patch (Request, Server_Config));
         end if;

         return Finalize_Response (Not_Found_Response);
      end if;

      if Method /= Dasyure_HTTP_Request.GET and then Method /= Dasyure_HTTP_Request.HEAD then
         return Finalize_Response (Not_Found_Response);
      end if;

      if URI = "/.well-known/webfinger" then
         return Finalize_Response
           (Dasyure_Webfinger.Handle (Request, Server_Config));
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
           (Dasyure_MastoAPI.Handle_Get (Request, Server_Config));
      elsif URI'Length >= 7
        and then URI (URI'First .. URI'First + 6) = "/oauth/"
      then
         return Finalize_Response
           (Dasyure_MastoAPI.Handle_Get (Request, Server_Config));
      elsif URI = "/manifest.webmanifest" or else URI = "/sw.js" then
         return Finalize_Response (Dasyure_UI.Static_Asset (Request));
      elsif URI'Length >= 20
        and then URI (URI'First .. URI'First + 19) = "/static/semantic-ui/"
      then
         return Finalize_Response (Dasyure_UI.Static_Asset (Request));
      elsif Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI (URI) then
         return Finalize_Response (Dasyure_UI.Static_Asset (Request));
      elsif URI'Length >= 8
        and then URI (URI'First .. URI'First + 6) = "/emoji/"
      then
         return Finalize_Response (Remote_Emoji_Asset);
      elsif URI = "/health" then
         return Finalize_Response
           (Dasyure_HTTP_Response.Build
              ("application/json",
               "{""status"":""ok"",""service"":""dasyure""}"));
      elsif URI = "/authorize_interaction" then
         return Finalize_Response
           (Dasyure_UI.Authorize_Interaction_Page (Request, Server_Config));
      elsif (URI = "/actor" or else URI = "/actor/outbox")
        and then Dasyure_Actor.Application_URL (Server_Config) /= ""
      then
         return Finalize_Response
           (Dasyure_HTTP_Response.Build
              ("application/activity+json",
               (if URI = "/actor"
                then Dasyure_Actor.Application_JSON (Server_Config)
                else Dasyure_Actor.Application_Outbox_JSON
                       (Server_Config))));
      elsif URI = "/leave" then
         return Finalize_Response
           (Dasyure_UI.Leave_Page (Request, Server_Config));
      elsif URI = "/share" then
         return Finalize_Response
           (Dasyure_UI.Share_Page (Request, Server_Config));
      elsif URI = "/auth-int-bridge" then
         return Finalize_Response
           (Dasyure_UI.Auth_Interaction_Bridge (Request, Server_Config));
      elsif URI = "/" then
         return Finalize_Response
           (Dasyure_UI.Greeting_Page (Request, Server_Config));
      else
         return Finalize_Response
           (Dasyure_ActivityPub.Handle_Get (Request, Server_Config));
      end if;
      end Dispatch;
   begin
      --  This task serves HTTP: a publication it makes waits on the
      --  journal on HTTP's budget (doc/spool-memory.md).  Task-local.
      Dasyure_Spool_IO.V2.Set_HTTP_Task;
      -- The strict-shape gate runs first, before ANY logging of raw
      -- request data (method/URI/headers can be attacker-controlled and
      -- unbounded in length until this check runs) and before the
      -- exemption/gate logic below: a malformed request or a bogus
      -- protocol-upgrade attempt is rejected regardless of which URI it
      -- targets, S2S included. One proven decision function
      -- (Dasyure_HTTP_Strict_Helpers.Classify) is the single source of
      -- truth for the verdict; this case statement only maps that
      -- verdict to a response, it does not re-derive it.
      case Dasyure_HTTP_Strict.Gate_Decision (Request) is
         when Dasyure_HTTP_Strict_Helpers.Reject_Malformed =>
            Dasyure_Log.Error_XULF
              (Context => "http.strict",
               Event   => "deny",
               Reason  => "request-not-accepted",
               File    => "src/http/dasyure_http.adb",
               Line    => 601,
               Site    => "xulf-be17ca29-65de-429c-8f55-58288748a129",
               Extra   =>
                 Dasyure_Log.Field ("method", Dasyure_HTTP_Request.Method (Request))
                 & Dasyure_Log.Field ("uri", URI));
            return Finalize_Response (Bad_Request_Response);
         when Dasyure_HTTP_Strict_Helpers.Reject_Websocket =>
            Dasyure_Log.Error_XULF
              (Context => "http.strict",
               Event   => "deny",
               Reason  => "websocket-not-implemented",
               File    => "src/http/dasyure_http.adb",
               Line    => 615,
               Site    => "xulf-b76f8e29-25b3-467c-a7c5-d38015b61368",
               Extra   =>
                 Dasyure_Log.Field ("method", Dasyure_HTTP_Request.Method (Request))
                 & Dasyure_Log.Field ("uri", URI));
            return Finalize_Response (Bad_Request_Response);
         when Dasyure_HTTP_Strict_Helpers.Accept_Request =>
            null;
      end case;

      Dasyure_Log.Debug_XULF
        (Context => "http.request",
         Event   => "received",
         Reason  => "request-dispatch",
         File    => "src/http/dasyure_http.adb",
         Line    => 345,
         Site    => "xulf-6f93b263-3edf-4201-b8bd-2833b5032edb",
         Extra   =>
           Dasyure_Log.Field ("method", Dasyure_HTTP_Request.Method (Request))
           & Dasyure_Log.Field ("uri", URI)
           & Dasyure_Log.Field ("request-path", Dasyure_HTTP_Request.URI (Request))
           & Dasyure_Log.Field ("query", "n/a"),
         Required_Fields => "method,uri,request-path,query");

      --  The temporary HMAC guard cookie and its conservative password-
      --  attempt budget are owned by Dasyure_Rate_Limit and remain
      --  independent of congestion control. Only an already-authenticated
      --  Mastodon-compatible C2S API request enters this window. Public
      --  pages, OAuth/login, protocol discovery and signed ActivityPub S2S
      --  traffic never compete with the browser/API client for its slots.
      if not Dasyure_C2S_Congestion_Helpers.Is_C2S_API_URI (URI) then
         return Dispatch;
      end if;

      declare
         Start : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
         UID : constant String :=
           Dasyure_Request_Auth.Existing_Credential_UID
             (Request, Server_Config);
      begin
         if not Dasyure_Authentication_Helpers.Is_Authenticated (UID) then
            return Dispatch;
         end if;

         declare
            Acquired : Boolean := False;
            Snapshot : Dasyure_C2S_Congestion.Window_Snapshot;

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
               Event : Dasyure_C2S_Congestion.Window_Event;
            begin
               Dasyure_C2S_Congestion.Release
                 (Elapsed, Event, Snapshot);
               Acquired := False;
               Dasyure_Log.Debug_XULF
                 (Context => "rate-limit.c2s",
                  Event   => "release",
                  Reason  =>
                    (case Event is
                       when Dasyure_C2S_Congestion.Window_Increased =>
                         "congestion-window-increased",
                       when Dasyure_C2S_Congestion.Window_Decreased =>
                         "congestion-window-decreased",
                       when Dasyure_C2S_Congestion.Window_Stable =>
                         "congestion-window-stable"),
                  File    => "src/http/dasyure_http.adb",
                  Line    => 763,
                  Site    => "xulf-cc1e7109-66bb-4cb5-95c7-5a32a4925958",
                  Extra   =>
                    Dasyure_Log.Field ("method", Dasyure_HTTP_Request.Method (Request))
                    & Dasyure_Log.Field ("uri", URI)
                    & Dasyure_Log.Field ("uid", UID)
                    & Dasyure_Log.Field ("outcome", Outcome)
                    & Dasyure_Log.Field ("status", Status)
                    & Dasyure_Log.Field ("elapsed-us", Integer (Elapsed))
                    & Dasyure_Log.Field
                        ("inflight", Integer (Snapshot.In_Flight))
                    & Dasyure_Log.Field
                        ("window", Integer (Snapshot.Window))
                    & Dasyure_Log.Field
                        ("srtt-us", Integer (Snapshot.SRTT_Micros))
                    & Dasyure_Log.Field
                        ("rttvar-us", Integer (Snapshot.RTTVAR_Micros))
                    & Dasyure_Log.Field
                        ("ack-credit", Integer (Snapshot.Ack_Credit))
                    & Dasyure_Log.Field
                        ("saturated", Boolean'Image (Snapshot.Was_Saturated)),
                  Required_Fields =>
                    "method,uri,uid,outcome,status,elapsed-us,inflight,window,"
                    & "srtt-us,rttvar-us,ack-credit,saturated");
            end Release_And_Log;
         begin
            Dasyure_C2S_Congestion.Try_Acquire (Acquired, Snapshot);
            if not Acquired then
               Dasyure_Log.Info_XULF
                 (Context => "rate-limit.c2s",
                  Event   => "reject",
                  Reason  => "congestion-window-full",
                  File    => "src/http/dasyure_http.adb",
                  Line    => 803,
                  Site    => "xulf-4b5ead5c-5d56-4eb6-9bc6-23c29ccb2399",
                  Extra   =>
                    Dasyure_Log.Field ("method", Dasyure_HTTP_Request.Method (Request))
                    & Dasyure_Log.Field ("uri", URI)
                    & Dasyure_Log.Field ("uid", UID)
                    & Dasyure_Log.Field
                        ("inflight", Integer (Snapshot.In_Flight))
                    & Dasyure_Log.Field
                        ("window", Integer (Snapshot.Window))
                    & Dasyure_Log.Field
                        ("srtt-us", Integer (Snapshot.SRTT_Micros))
                    & Dasyure_Log.Field
                        ("rttvar-us", Integer (Snapshot.RTTVAR_Micros))
                    & Dasyure_Log.Field
                        ("ack-credit", Integer (Snapshot.Ack_Credit))
                    & Dasyure_Log.Field ("retry-after-seconds", 1),
                  Required_Fields =>
                    "method,uri,uid,inflight,window,srtt-us,rttvar-us,"
                    & "ack-credit,retry-after-seconds");
               return Finalize_Response (Too_Many_Requests_Response);
            end if;

            declare
               Result : constant Dasyure_HTTP_Response.Data := Dispatch;
            begin
               Release_And_Log
                 ("response",
                  Dasyure_HTTP_Messages.Image (Dasyure_HTTP_Response.Status_Code (Result)));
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
         Dasyure_Log.Error_XULF
           (Context => "http.callback",
            Event   => "unhandled-exception",
            Reason  => "internal-error",
            File    => "src/http/dasyure_http.adb",
            Line    => 685,
            Site    => "xulf-2e6a5b0e-3f0e-4b8a-9f0b-3f3b8b2a9c31",
            Extra   =>
              Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (E))
              & Dasyure_Log.Field
                ("method", Dasyure_HTTP_Request.Method (Request))
              & Dasyure_Log.Field
                ("uri", Dasyure_HTTP_Request.URI (Request)),
            Required_Fields => "exception,method,uri");
         return Finalize_Response (Internal_Error_Response);
   end Callback;
end Dasyure_HTTP;
