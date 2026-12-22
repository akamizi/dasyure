with Dasyure_HTTP_Helpers;
with Dasyure_String_Helpers;

package Dasyure_OAuth_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Is_OAuth_JSON_Content_Type (Value : String) return Boolean
   is
     (Dasyure_HTTP_Helpers.Content_Type_Matches
        (Value, "application/json"))
   with Global => null;

   function Is_OAuth_Form_Content_Type (Value : String) return Boolean
   is
     (Dasyure_HTTP_Helpers.Content_Type_Matches
        (Value, "application/x-www-form-urlencoded"))
   with Global => null;

   function OAuth_Authorize_Arguments_OK
     (Client_ID     : String;
      Redirect_URI  : String;
      Response_Type : String) return Boolean
     with
       Global => null,
       Post =>
         OAuth_Authorize_Arguments_OK'Result =
           (Dasyure_String_Helpers.Is_Present (Client_ID)
            and then Dasyure_String_Helpers.Is_Present (Redirect_URI)
            and then Response_Type = "code");

   function OAuth_Login_Arguments_OK
     (Login        : String;
      Password     : String;
      Redirect_URI : String;
      Client_ID    : String) return Boolean
     with
       Global => null,
       Post =>
         OAuth_Login_Arguments_OK'Result =
           (Dasyure_String_Helpers.Is_Present (Login)
            and then Dasyure_String_Helpers.Is_Present (Password)
            and then Dasyure_String_Helpers.Is_Present (Redirect_URI)
            and then Dasyure_String_Helpers.Is_Present (Client_ID));

   function OAuth_Basic_Login_Arguments_OK
     (Login    : String;
      Password : String) return Boolean
     with
       Global => null,
       Post =>
         OAuth_Basic_Login_Arguments_OK'Result =
           (Dasyure_String_Helpers.Is_Present (Login)
            and then Dasyure_String_Helpers.Is_Present (Password));

   function OAuth_Canonical_Login (Value, Host : String) return String
     with Global => null;

   function OAuth_Token_Arguments_OK
     (Grant_Type    : String;
      Code          : String;
      Client_ID     : String;
      Client_Secret : String;
      Redirect_URI  : String) return Boolean
     with
       Global => null,
       Post =>
         OAuth_Token_Arguments_OK'Result =
           ((Grant_Type = "client_credentials"
             or else
               (Grant_Type = "authorization_code"
                and then Dasyure_String_Helpers.Is_Present (Code)))
            and then Dasyure_String_Helpers.Is_Present (Client_ID)
            and then Dasyure_String_Helpers.Is_Present (Client_Secret)
            and then Dasyure_String_Helpers.Is_Present (Redirect_URI));

   -- Both /oauth/authorize and the token exchange must reject a
   -- redirect_uri that differs from the one recorded when the client
   -- registered (App_Save at POST /api/v1/apps). Without this, an
   -- authorization code minted for one client's real redirect target could
   -- be redirected to an attacker-controlled URL instead by supplying a
   -- different redirect_uri on the authorize request -- the classic
   -- authorization-code-interception setup.
   function Redirect_URI_Matches
     (Registered, Requested : String) return Boolean
     with
       Global => null,
       Post =>
         Redirect_URI_Matches'Result =
           (Registered /= "" and then Registered = Requested);

   -- The token exchange must present the exact code minted for this app's
   -- most recent successful login (App.Set_Field ("code", ...) in
   -- Login_Post), not merely any non-empty string. Without this, whoever
   -- holds a client's client_id/client_secret could mint fresh access
   -- tokens for whichever account last completed that app's login flow,
   -- indefinitely and without a new authorization, since nothing tied the
   -- exchanged code to a specific, single-use grant.
   function Authorization_Code_Valid
     (Stored_Code, Submitted_Code : String) return Boolean
     with
       Global => null,
       Post =>
         Authorization_Code_Valid'Result =
           (Stored_Code /= "" and then Stored_Code = Submitted_Code);

   function OAuth_Revoke_Arguments_OK
     (Token_ID      : String;
      Client_ID     : String;
      Client_Secret : String) return Boolean
     with
       Global => null,
       Post =>
         OAuth_Revoke_Arguments_OK'Result =
           (Dasyure_String_Helpers.Is_Present (Token_ID)
            and then Dasyure_String_Helpers.Is_Present (Client_ID)
            and then Dasyure_String_Helpers.Is_Present (Client_Secret));

   function OAuth_Is_OOB_Redirect (Redirect_URI : String) return Boolean
     with
       Global => null,
       Post =>
         OAuth_Is_OOB_Redirect'Result =
           (Redirect_URI = "urn:ietf:wg:oauth:2.0:oob");

   function Contains_Character
     (Value  : String;
      Needle : Character) return Boolean
     with
       Global => null,
       Post =>
         Contains_Character'Result =
           (for some Index in Value'Range => Value (Index) = Needle);

   function OAuth_Redirect_Code_Separator
     (Redirect_URI : String) return Character
     with
       Global => null,
       Post =>
         (if Contains_Character (Redirect_URI, '?')
          then OAuth_Redirect_Code_Separator'Result = '&'
          else OAuth_Redirect_Code_Separator'Result = '?');

   function Is_Form_Source_Character (Ch : Character) return Boolean is
     (Ch in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | '-' | '+' | ':' | '/')
   with Global => null;

   -- The login page posts to this server, which answers with a 303 to the
   -- app's redirect_uri, and a browser checks CSP form-action on that
   -- redirect too.  The page's form-action therefore names the scheme and
   -- authority of the redirect_uri as well: a prefix of it, made only of
   -- characters that cannot end a CSP source or directive, at most 255,
   -- "" when it has no "scheme://authority" (the out-of-band urn among
   -- them).
   function OAuth_Redirect_Form_Source (Redirect_URI : String) return String
     with
       Global => null,
       Post =>
         OAuth_Redirect_Form_Source'Result'Length <= 255
         and then
           (OAuth_Redirect_Form_Source'Result = ""
            or else
              (Dasyure_String_Helpers.Starts_With
                 (Redirect_URI, OAuth_Redirect_Form_Source'Result)
               and then
                 (for all Index in OAuth_Redirect_Form_Source'Result'Range =>
                    Is_Form_Source_Character
                      (OAuth_Redirect_Form_Source'Result (Index)))));

   --  What a token may do when nothing narrowed it: an app registered
   --  before scopes were recorded, and the logins made with a password.
   All_Scopes : constant String := "read write follow push profile";

   --  Whether Name is one of the space-separated names in List.
   function Has_Scope (List, Name : String) return Boolean
     with Global => null;

   --  Whether List grants Name, itself or as part of "read" or "write".
   function Covers (List, Name : String) return Boolean
     with Global => null;

   --  The scopes of Requested that Allowed covers; all of Allowed when
   --  nothing is requested.
   function Narrow_Scopes (Requested, Allowed : String) return String
     with
       Global => null,
       Subprogram_Variant => (Decreases => Requested'Length),
       Post =>
         (if Requested /= ""
          then Narrow_Scopes'Result'Length <= Requested'Length);

   --  Whether a token granted these scopes may make this Mastodon API
   --  request.  Reading is a GET or HEAD; Path carries no query.
   function Scope_Permits
     (Granted : String;
      Reading : Boolean;
      Path    : String) return Boolean
     with Global => null;

   function OAuth_State_Provided (State : String) return Boolean
     with
       Global => null,
       Post =>
         OAuth_State_Provided'Result =
           Dasyure_String_Helpers.Is_Present (State);
end Dasyure_OAuth_Helpers;
