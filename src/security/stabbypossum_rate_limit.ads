with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;

package Stabbypossum_Rate_Limit is

   -- In-process login-abuse protection for C2S authentication. S2S
   -- federation has its own trust model via HTTP Signatures and never
   -- touches this guard.
   --
   --   * Login-abuse guard, checked only for C2S application calls
   --     without a valid token: a request must carry a guard cookie this
   --     process actually issued (HMAC-signed, Guard_Cookie_Value
   --     verifies it) or it is never allowed to compare a password at
   --     all -- there is no shared no-identity fallback budget an
   --     attacker could exhaust to lock out every other caller. A
   --     verified cookie is throttled per-cookie-value (5 failures/30s);
   --     an attacker needs a fresh, genuinely-issued cookie for each
   --     burst of attempts, and minting one costs a full round trip, not
   --     nothing. A valid token skips this guard entirely (it isn't
   --     attempting to log in).
   --
   -- The authenticated C2S congestion window is deliberately separate in
   -- Stabbypossum_C2S_Congestion. Keeping it out of this package prevents the
   -- temporary login cookie from being confused with an authenticated API
   -- credential again.

   Guard_Cookie_Name : constant String := "instance_gate";
   Guard_Cookie_Max_Age_Seconds : constant := 300;

   function Guard_Cookie_Value (Request : Stabbypossum_HTTP_Request.Data) return String;
   -- "" if the request carries no (or an invalid-shaped, or unsigned)
   -- guard cookie.

   procedure Set_Guard_Cookie
     (Response : in out Stabbypossum_HTTP_Response.Data;
      Config   : Stabbypossum_Server_Config.Server_Config);
   -- Issues a fresh guard cookie value and attaches it to Response via
   -- Set-Cookie (HttpOnly, Secure when Config's protocol is https,
   -- SameSite=Lax, short Max-Age).

   function Guard_Cookie_Priming_Redirect
     (Location : String;
      Config   : Stabbypossum_Server_Config.Server_Config) return Stabbypossum_HTTP_Response.Data;
   -- 302 to Location with a freshly issued guard cookie attached. Every
   -- cookie-gated login endpoint (HTTP Basic on /admin, the OAuth
   -- authorize login form, the snac-compat token endpoints) must use
   -- this -- not a bare failure response -- when it is reached with no
   -- verified guard cookie: Check_Password never lets such an attempt
   -- compare a password at all, so without this the caller would have
   -- no way to ever obtain a cookie and retry.

   function Cookie_Attempt_Allowed (Cookie : String) return Boolean;
   procedure Record_Cookie_Failure (Cookie : String);
   procedure Record_Cookie_Success (Cookie : String);
   -- Login-abuse guard, tier 2. Record_Cookie_Success clears the
   -- cookie's failure record (a successful login should not leave a
   -- lingering failure count).

   procedure Add_Security_Headers
     (Response : in out Stabbypossum_HTTP_Response.Data;
      Config   : Stabbypossum_Server_Config.Server_Config);
   -- Unconditionally adds Strict-Transport-Security when Config's
   -- protocol is https (meaningless, and not sent, over plain HTTP).
   -- Meant to be called once, at the outermost wrapper around every
   -- response this server sends, not scattered across individual
   -- handlers.

end Stabbypossum_Rate_Limit;
