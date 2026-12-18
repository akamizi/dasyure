with Dasyure_String_Helpers;

package Dasyure_HTTP_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Is_Control_Character (Ch : Character) return Boolean
     with
       Global => null,
       Post =>
         Is_Control_Character'Result =
           (Character'Pos (Ch) < 32 or else Character'Pos (Ch) = 127);

   function Has_Control_Character (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Has_Control_Character'Result =
           (for some Index in Value'Range =>
              Is_Control_Character (Value (Index)));

   function Has_Backslash (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Has_Backslash'Result =
           (for some Index in Value'Range => Value (Index) = '\');

   function Has_Fragment_Mark (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Has_Fragment_Mark'Result =
           (for some Index in Value'Range => Value (Index) = '#');

   function Has_Double_Slash (Path : String) return Boolean
     with Global => null;

   function Has_Dot_Component (Path : String) return Boolean
     with Global => null;

   function Has_Parent_Component (Path : String) return Boolean
     with Global => null;

   function Has_Dangerous_Percent_Encoding (Path : String) return Boolean
     with Global => null;

   function Content_Type_Matches
     (Value      : String;
      Media_Type : String) return Boolean
     with Global => null;

   function Content_Type_Base_Ends_With
     (Value  : String;
      Suffix : String) return Boolean
     with Global => null;

   function Is_Canonical_HTTP_Path (Path : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Canonical_HTTP_Path'Result then
            Path'Length > 0
            and then Path (Path'First) = '/'
            and then not Has_Control_Character (Path)
            and then not Has_Backslash (Path)
            and then not Has_Fragment_Mark (Path)
            and then not Has_Double_Slash (Path)
            and then not Has_Dot_Component (Path)
            and then not Has_Parent_Component (Path)
            and then not Has_Dangerous_Percent_Encoding (Path));

   function Is_Canonical_Request_URI (URI : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Canonical_Request_URI'Result then
            URI'Length > 0
            and then not Has_Control_Character (URI)
            and then not Has_Backslash (URI)
            and then not Has_Fragment_Mark (URI)
            and then
              Is_Canonical_HTTP_Path
                (Dasyure_String_Helpers.Strip_Query (URI)));

   --  True only for a genuine `/admin` dashboard route: a bounded "admin"
   --  path segment that is not itself the URI's leading (username) segment.
   --  A path whose *first* segment happens to equal "admin" -- e.g. the
   --  public profile of a local user registered under the username
   --  "admin", such as "/admin", "/admin/blog", or "/users/admin" -- must
   --  not match, since that segment names a user, not the admin route
   --  marker that follows a username (e.g. "/bob/admin",
   --  "/admin/admin" for user "admin" visiting their own dashboard).
   function Is_Admin_UI_URI (URI : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Admin_UI_URI'Result then URI'Length >= 6);

   --  True for URIs under Dasyure's own static asset prefix.  Kept as a
   --  named predicate so the route cannot drift from the prefix length
   --  when the product name changes.
   function Is_Dasyure_Static_Asset_URI (URI : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Dasyure_Static_Asset_URI'Result then URI'Length >= 16);

   --  The policy of every page but the admin ones.  Form_Source is one
   --  more place forms may be sent to, "" for none: the OAuth login page
   --  names the app's redirect_uri there, since the browser checks the
   --  redirect that follows the post too.
   function Public_Content_Security_Policy
     (Form_Source : String) return String
   is
     ("default-src 'none'; "
      & "script-src 'self'; "
      & "manifest-src 'self'; "
      & "worker-src 'self'; "
      & "style-src 'self' 'unsafe-inline'; "
      & "font-src 'self' data:; "
      & "img-src 'self' https: data:; "
      & "media-src 'self' https:; "
      & "connect-src 'self'; "
      & "form-action 'self'"
      & (if Form_Source = "" then "" else " " & Form_Source)
      & "; "
      & "base-uri 'self'; "
      & "frame-src 'none'; "
      & "frame-ancestors 'none'; "
      & "object-src 'none'")
   with
     Global => null,
     Pre    => Form_Source'Length <= 2048;
end Dasyure_HTTP_Helpers;
