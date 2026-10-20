with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Request_Auth is
   -- Validate an already-issued OAuth Bearer token. This never attempts a
   -- password login and is therefore safe at the rate-limit classification
   -- boundary.
   function Bearer_Token_UID
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config) return String;

   -- Validate credentials that were established before this request: OAuth
   -- Bearer token or UI session cookie. Unlike Authenticated_UID, this never
   -- performs a fresh HTTP Basic password check.
   function Existing_Credential_UID
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config) return String;

   -- Canonical API/UI-request authentication: OAuth Bearer first, then the
   -- narrowly-scoped private-UI Basic flow, then a private-UI session.
   function Authenticated_UID
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config) return String;

   function Is_Private_UI_Request
     (Request : Stabbypossum_HTTP_Request.Data) return Boolean;

   -- Canonical authorization gate for a concrete account's private Web UI.
   --  True when the browser says the request came from another site.
   --  Sec-Fetch-Site is sent by every current browser and cannot be set
   --  by the page making the request, so it separates a navigation the
   --  user started here from one a page elsewhere started for them.  An
   --  absent header is not treated as cross-site: old clients would
   --  otherwise stop working, and this guards the actions where that
   --  trade is acceptable.
   function Cross_Site_Request
     (Request : Stabbypossum_HTTP_Request.Data) return Boolean;

   --  Require_UI_Header decides whether the session cookie alone is
   --  enough.  It is not, for anything that acts: a cross-site form can
   --  send the cookie but cannot set a header, so demanding one is what
   --  separates a request the user made from one a page made for them.
   function Web_UI_Authorized
     (Request           : Stabbypossum_HTTP_Request.Data;
      User              : Stabbypossum_Storage.User;
      Config            : Stabbypossum_Server_Config.Server_Config;
      Require_UI_Header : Boolean := False) return Boolean;
end Stabbypossum_Request_Auth;
