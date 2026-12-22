--  The PWA contract at the HTTP layer: the root manifest and service
--  worker are served with the right media type and headers, versioned
--  static assets are immutable while unversioned ones revalidate, HTML
--  heads carry the manifest and registration, and every page policy
--  allows the worker and manifest the browser needs.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada.Text_IO.Unbounded_IO;

with Dasyure_Content_Type_Helpers;
with Dasyure_HTTP_Fields;
with Dasyure_HTTP_Helpers;
with Dasyure_HTTP_Request;
with Dasyure_HTTP_Response;
with Dasyure_UI;

procedure Dasyure_PWA_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Get (Target : String) return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_UI.Static_Asset
        (Dasyure_HTTP_Request.Build
           ("GET", Target, Dasyure_HTTP_Fields.Empty_List,
            Ada.Strings.Unbounded.Null_Unbounded_String));
   end Get;

   function Has (Text, Pattern : String) return Boolean is
     (Ada.Strings.Fixed.Index (Text, Pattern) /= 0);

   function Read_Static (Name : String) return String is
      File : Ada.Text_IO.File_Type;
      Line : Ada.Strings.Unbounded.Unbounded_String;
      Text : Ada.Strings.Unbounded.Unbounded_String;
   begin
      Ada.Text_IO.Open
        (File, Ada.Text_IO.In_File, "static/dasyure/" & Name);
      while not Ada.Text_IO.End_Of_File (File) loop
         Ada.Text_IO.Unbounded_IO.Get_Line (File, Line);
         Ada.Strings.Unbounded.Append (Text, Line);
         Ada.Strings.Unbounded.Append (Text, ASCII.LF);
      end loop;
      Ada.Text_IO.Close (File);
      return Ada.Strings.Unbounded.To_String (Text);
   end Read_Static;

   package Response renames Dasyure_HTTP_Response;
begin
   Check (Dasyure_Content_Type_Helpers.UI_Static_Content_Type
            ("manifest.webmanifest") = "application/manifest+json",
          "webmanifest media type");
   Check (Dasyure_Content_Type_Helpers.UI_Static_Content_Type
            ("sw.js") = "application/javascript",
          "service worker media type");

   declare
      Manifest : constant Response.Data := Get ("/manifest.webmanifest");
      Worker   : constant Response.Data := Get ("/sw.js");
      Icon     : constant Response.Data :=
        Get ("/static/dasyure/icons/icon-192.png?v=1");
      Plain : constant Response.Data :=
        Get ("/static/dasyure/icons/icon-192.png");
   begin
      Check (Response.Status_Code (Manifest) = 200, "manifest is served");
      Check (Response.Content_Type (Manifest) = "application/manifest+json",
             "manifest content type");
      Check (Has (Response.Header (Manifest, "Cache-Control"), "max-age=3600"),
             "manifest is revalidated hourly");
      Check (Response.Status_Code (Worker) = 200, "worker is served");
      Check (Response.Content_Type (Worker) = "application/javascript",
             "worker content type");
      Check (Response.Header (Worker, "Service-Worker-Allowed") = "/",
             "worker allowed at root scope");
      Check (Has (Response.Header (Worker, "Cache-Control"),
                  "no-cache, no-store"),
             "worker is never cached by the browser");
      Check (Response.Status_Code (Icon) = 200, "versioned icon is served");
      Check (Has (Response.Header (Icon, "Cache-Control"), "immutable"),
             "versioned asset is immutable");
      Check (Response.Status_Code (Plain) = 200, "plain icon is served");
      Check (not Has (Response.Header (Plain, "Cache-Control"), "immutable"),
             "plain asset is not immutable");
      Check (Response.File_Path (Manifest) /= ""
             and then Ada.Directories.Exists (Response.File_Path (Manifest)),
             "manifest streams from disk");
   end;

   declare
      Head : constant String := Dasyure_UI.PWA_Head;
      Policy : constant String :=
        Dasyure_HTTP_Helpers.Public_Content_Security_Policy ("");
   begin
      Check (Has (Head, "<link rel=""manifest"" href=""/manifest.webmanifest"">"),
             "head registers the manifest");
      Check (Has (Head, "<meta name=""theme-color"""), "head sets theme color");
      Check (Has (Head, "/static/dasyure/theme.css?v="),
             "head loads the versioned theme stylesheet");
      Check (Has (Head, "<script src=""/static/dasyure/theme.js?v="),
             "head loads the theme resolver synchronously");
      Check (Has (Head, "/static/dasyure/pwa.js?v="),
             "head loads the versioned registration script");
      Check (Has (Head, "/static/dasyure/viewer.js?v="),
             "head loads the versioned picture viewer");
      Check (Has (Policy, "script-src 'self'"), "CSP allows the theme script");
      Check (Has (Policy, "manifest-src 'self'"), "CSP allows the manifest");
      Check (Has (Policy, "worker-src 'self'"), "CSP allows the worker");
   end;

   declare
      Manifest_Text : constant String :=
        Read_Static ("manifest.webmanifest");
      Worker_Text : constant String :=
        Read_Static ("sw.js");
      Theme_CSS : constant String := Read_Static ("theme.css");
      Theme_JS  : constant String := Read_Static ("theme.js");
      Theme_CSS_Asset : constant Response.Data :=
        Get ("/static/dasyure/theme.css?v=1");
      Theme_JS_Asset : constant Response.Data :=
        Get ("/static/dasyure/theme.js?v=1");
   begin
      Check (Has (Manifest_Text, """start_url"": ""/"""),
             "manifest starts at the site root");
      Check (Has (Manifest_Text, """scope"": ""/"""),
             "manifest scope is the site root");
      Check (Has (Worker_Text, "CLEAR_CACHES"),
             "worker clears its cache on logout");
      Check (Has (Worker_Text, "request.mode === ""navigate"""),
             "worker never caches navigations");
      Check (Has (Worker_Text, "/static/dasyure/theme.css")
             and then Has (Worker_Text, "/static/dasyure/theme.js"),
             "worker precaches the theme assets");

      Check (Response.Status_Code (Theme_CSS_Asset) = 200
             and then Response.Content_Type (Theme_CSS_Asset) = "text/css",
             "theme stylesheet is served as CSS");
      Check (Response.Status_Code (Theme_JS_Asset) = 200
             and then Response.Content_Type (Theme_JS_Asset)
               = "application/javascript",
             "theme script is served as JavaScript");
      Check (Has (Response.Header (Theme_CSS_Asset, "Cache-Control"),
                  "immutable")
             and then Has (Response.Header (Theme_JS_Asset, "Cache-Control"),
                           "immutable"),
             "versioned theme assets are immutable");
      Check (Has (Theme_CSS, ":root[data-theme=""dark""]")
             and then Has (Theme_CSS, "--xeno-bg: #121316"),
             "theme stylesheet defines the resolved dark palette");
      Check (Has (Theme_CSS, ":where(:root[data-theme=""dark""]) .ui.button"),
             "dark Semantic rules keep their light specificity");
      Check (Has (Theme_CSS, "--xeno-chart-blue")
             and then Has (Theme_CSS, "--xeno-toggle-bg"),
             "theme stylesheet carries chart and toggle colours");
      Check (Has (Theme_CSS, "body.xeno-oauth")
             and then Has (Theme_CSS, ".xeno-theme-toggle"),
             "theme stylesheet covers sign-in pages and the toggle");
      Check (Has (Theme_JS, """dasyure-theme""")
             and then Has (Theme_JS, "prefers-color-scheme: dark")
             and then Has (Theme_JS, "data-theme")
             and then Has (Theme_JS, "xeno-theme-toggle")
             and then Has (Theme_JS, "localStorage")
             and then Has (Theme_JS, "aria-label"),
             "theme script resolves, stores and exposes the toggle");
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("pwa selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_PWA_Selftest;
