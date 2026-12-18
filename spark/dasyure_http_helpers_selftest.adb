--  Focused regression test for Dasyure_HTTP_Helpers.Is_Admin_UI_URI.
--
--  This is a standalone driver (not wired into any .gpr Main) so it can be
--  compiled and run in isolation against just the HTTP/string helper
--  units it depends on:
--
--    gnatmake -I spark spark/dasyure_http_helpers_selftest.adb \
--      -o /tmp/http_helpers_selftest
--    /tmp/http_helpers_selftest
--
--  It guards against a defect where Is_Admin_UI_URI matched any path
--  segment literally equal to "admin" ANYWHERE in the URI, not just a
--  genuine `/admin` dashboard route. Since this project's per-user routes
--  are shaped "/<uid>[/rest]" (or "/users/<uid>[/rest]"; see
--  Split_User_Path in dasyure_activitypub.adb) with no reserved-username
--  check (Validate_UID in dasyure_storage.adb accepts any alphanumeric/
--  "_"/"-" string), a local user registered under the username "admin"
--  had their public, anonymous profile pages -- e.g. "/admin",
--  "/admin/blog" -- misclassified as an admin dashboard route and served
--  the script-permitting Admin CSP instead of the script-forbidding
--  Public CSP (see RULES.md's CSP section). The fix requires the matched
--  "admin" segment to not itself be the URI's leading (username) segment,
--  while still recognizing every genuine "/<uid>/admin[...]" dashboard
--  route for any uid, including a real dashboard owned by a user named
--  "admin" (e.g. "/admin/admin").

with Ada.Text_IO;
with Ada.Command_Line;

with Dasyure_HTTP_Helpers;
with Dasyure_HTTP_In_Helpers;

procedure Dasyure_HTTP_Helpers_Selftest is
   Failures : Natural := 0;

   procedure Check (Description : String; Passed : Boolean) is
   begin
      if Passed then
         Ada.Text_IO.Put_Line ("ok - " & Description);
      else
         Ada.Text_IO.Put_Line ("FAIL - " & Description);
         Failures := Failures + 1;
      end if;
   end Check;

   procedure Check_Admin_UI_URI (URI : String; Expected : Boolean) is
      Actual : constant Boolean :=
        Dasyure_HTTP_Helpers.Is_Admin_UI_URI (URI);
   begin
      Check
        ("Is_Admin_UI_URI (""" & URI & """) = "
         & Boolean'Image (Expected),
         Actual = Expected);
   end Check_Admin_UI_URI;
begin
   --  Genuine admin dashboard routes: "admin" follows a non-empty
   --  username segment (the shape every real dashboard link and route
   --  match in this codebase uses -- see dasyure_ui.adb's
   --  `Actor & "/admin/..."` link generation and the `Rest = "admin"` /
   --  `Starts_With (Rest, "admin/")` route match in
   --  dasyure_activitypub.adb's Handle_Get).
   Check_Admin_UI_URI ("/bob/admin", True);
   Check_Admin_UI_URI ("/bob/admin/dashboard", True);
   Check_Admin_UI_URI ("/bob/admin/user-setup/advanced", True);
   Check_Admin_UI_URI ("/users/bob/admin", True);

   --  A user literally named "admin" still gets Admin CSP on their own
   --  real, authenticated dashboard (gated by Web_UI_Authorized) --
   --  "admin" here is not the leading segment, it follows the "admin"
   --  username segment.
   Check_Admin_UI_URI ("/admin/admin", True);
   Check_Admin_UI_URI ("/admin/admin/user-setup", True);

   --  The reported hole: a public, anonymous profile page (or subpage)
   --  belonging to a local user registered under the username "admin"
   --  must NOT be classified as an admin route -- "admin" here is the
   --  URI's leading (username) segment, not the dashboard marker.
   Check_Admin_UI_URI ("/admin", False);
   Check_Admin_UI_URI ("/admin/blog", False);
   Check_Admin_UI_URI ("/admin/dashboard", False);
   Check_Admin_UI_URI ("/users/admin", False);
   Check_Admin_UI_URI ("/users/admin/blog", False);

   --  "admin" as a non-leading, non-route-marker segment elsewhere in
   --  the path must not spuriously match either.
   Check_Admin_UI_URI ("/foo/adminx", False);
   Check_Admin_UI_URI ("/foo/xadmin", False);
   Check_Admin_UI_URI ("", False);
   Check_Admin_UI_URI ("/", False);

   --  Dasyure's own static asset prefix must match regardless of the
   --  shorter product name; the old fixed-offset check was left behind
   --  when renaming Stabbypossum and made every UI asset return 404.
   Check
     ("Is_Dasyure_Static_Asset_URI (/static/dasyure/default-icon.png)",
      Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI
        ("/static/dasyure/default-icon.png"));
   Check
     ("Is_Dasyure_Static_Asset_URI (/static/dasyure/ui.js?v=1)",
      Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI
        ("/static/dasyure/ui.js?v=1"));
   Check
     ("Is_Dasyure_Static_Asset_URI (/static/dasyure/)",
      Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI
        ("/static/dasyure/"));
   Check
     ("not Is_Dasyure_Static_Asset_URI (/static/dasyure)",
      not Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI
        ("/static/dasyure"));
   Check
     ("not Is_Dasyure_Static_Asset_URI (/static/stabbypossum/x)",
      not Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI
        ("/static/stabbypossum/x"));
   Check
     ("not Is_Dasyure_Static_Asset_URI (/static/xenomorph/x)",
      not Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI
        ("/static/xenomorph/x"));
   Check
     ("not Is_Dasyure_Static_Asset_URI (/static/semantic-ui/x)",
      not Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI
        ("/static/semantic-ui/x"));
   Check
     ("not Is_Dasyure_Static_Asset_URI (empty)",
      not Dasyure_HTTP_Helpers.Is_Dasyure_Static_Asset_URI (""));

   --  The body cap applied before libmicrohttpd buffers a request.
   declare
      package In_Helpers renames Dasyure_HTTP_In_Helpers;

      procedure Check_Limit
        (Label : String; Method, Target, Content_Type, Prefix : String;
         Expected : Natural)
      is
         Actual : constant Natural :=
           In_Helpers.Request_Body_Limit
             (Method, Target, Content_Type, Prefix);
      begin
         Check
           (Label & " (got" & Natural'Image (Actual)
            & ", expected" & Natural'Image (Expected) & ")",
            Actual = Expected);
      end Check_Limit;

      JSON : constant String := "application/json";
      Activity : constant String :=
        "application/activity+json; charset=utf-8";
      Form : constant String :=
        "application/x-www-form-urlencoded; charset=utf-8";
      Multipart : constant String :=
        "multipart/form-data; boundary=------------------------xyz";
   begin
      --  ActivityPub inboxes are capped at the ActivityPub message size
      --  whatever the declared type; JSON, form and text get their own.
      Check_Limit ("inbox activity JSON", "POST", "/inbox", Activity, "",
                   In_Helpers.Max_Activity_JSON_Length);
      Check_Limit ("shared inbox JSON", "POST", "/shared-inbox", JSON, "",
                   In_Helpers.Max_Activity_JSON_Length);
      Check_Limit ("user inbox form", "POST", "/users/alice/inbox", Form, "",
                   In_Helpers.Max_Activity_JSON_Length);
      Check_Limit ("generic JSON statuses", "POST", "/api/v1/statuses",
                   JSON, "", In_Helpers.Max_Generic_JSON_Length);
      Check_Limit ("form login", "POST", "/oauth/token", Form, "",
                   In_Helpers.Max_Form_Length);
      Check_Limit ("text body", "POST", "/webmention-hook", "text/plain",
                   "", In_Helpers.Max_Text_Length);
      Check_Limit ("unknown type falls back", "POST", "/somewhere",
                   "application/octet-stream", "",
                   In_Helpers.Max_Generic_JSON_Length);

      --  Multipart is for the endpoints that consume uploaded files.
      Check_Limit ("media upload v1", "POST", "/api/v1/media", Multipart,
                   "", In_Helpers.Max_Multipart_Length);
      Check_Limit ("media upload v2 with query", "POST",
                   "/api/v2/media?foo=1", Multipart, "",
                   In_Helpers.Max_Multipart_Length);
      Check_Limit ("update credentials", "PATCH",
                   "/api/v1/accounts/update_credentials", Multipart, "",
                   In_Helpers.Max_Multipart_Length);
      Check_Limit ("UI settings upload", "POST",
                   "/alice/admin/settings/profile", Multipart, "",
                   In_Helpers.Max_Multipart_Length);
      Check_Limit ("UI users-path account list upload", "POST",
                   "/users/alice/admin/settings/account_lists/following",
                   Multipart, "", In_Helpers.Max_Multipart_Length);
      Check_Limit ("UI resettle key upload", "POST",
                   "/alice/admin/user-setup/advanced/resettle/key",
                   Multipart, "", In_Helpers.Max_Multipart_Length);
      Check_Limit ("statuses refuse multipart", "POST",
                   "/api/v1/statuses", Multipart, "", 0);
      Check_Limit ("inbox refuses multipart", "POST", "/inbox",
                   Multipart, "", 0);
      Check_Limit ("admin setup refuses multipart", "POST",
                   "/alice/admin/instance-setup", Multipart, "", 0);
      Check_Limit ("wrong method refuses multipart", "PUT",
                   "/api/v1/media", Multipart, "", 0);

      --  A configured URL prefix is stripped before matching, as the
      --  router does; without it a prefixed upload is not recognised.
      Check_Limit ("prefixed media upload", "POST",
                   "/sub/api/v1/media", Multipart, "/sub",
                   In_Helpers.Max_Multipart_Length);
      Check_Limit ("prefixed UI upload", "POST",
                   "/sub/users/alice/admin/settings/profile", Multipart,
                   "/sub", In_Helpers.Max_Multipart_Length);
      Check_Limit ("prefixed inbox", "POST", "/sub/inbox", Activity,
                   "/sub", In_Helpers.Max_Activity_JSON_Length);
      Check_Limit ("unprefixed upload refused", "POST",
                   "/api/v1/media", Multipart, "/sub", 0);
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("http-helpers-selftest: all checks passed");
   else
      Ada.Text_IO.Put_Line
        ("http-helpers-selftest: "
         & Natural'Image (Failures) & " check(s) failed");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_HTTP_Helpers_Selftest;
