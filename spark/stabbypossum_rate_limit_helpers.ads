package Stabbypossum_Rate_Limit_Helpers
  with SPARK_Mode
is
   pragma Pure;

   -- Pure decision layer for Stabbypossum_Rate_Limit's login-abuse guard,
   -- keyed entirely on the (HMAC-signed, so
   --     unforgeable) guard cookie: a request with no verified cookie is
   --     never allowed to compare a password at all (Login_Gate_Decision)
   --     -- there is no shared "no identity" fallback budget for an
   --     attacker to exhaust and lock out every other caller with. A
   -- request that does carry a verified cookie is throttled by repeated
   -- wrong passwords, per cookie value (Attempt_Allowed). Authenticated
   -- C2S congestion control lives in its own dedicated SPARK helper.

   function Attempt_Allowed
     (Failures                   : Natural;
      Seconds_Since_Last_Failure : Natural;
      Max_Failures                : Positive;
      Lockout_Seconds              : Positive) return Boolean
     with
       Global => null,
       Post =>
         Attempt_Allowed'Result =
           (Failures < Max_Failures
            or else Seconds_Since_Last_Failure >= Lockout_Seconds);

   -- Single source of truth for "which case are we in" for the
   -- login-abuse guard: decided once, up front, from what the request
   -- already carries.
   type Request_Tier is (Unguarded, Guarded, Authenticated);

   function Classify_Tier
     (Has_Valid_Token  : Boolean;
      Has_Guard_Cookie : Boolean) return Request_Tier
     with
       Global => null,
       Post   =>
         (if Has_Valid_Token then Classify_Tier'Result = Authenticated
          elsif Has_Guard_Cookie then Classify_Tier'Result = Guarded
          else Classify_Tier'Result = Unguarded);

   -- Single choke point for whether a login attempt (password
   -- comparison) is allowed to proceed at all. An Unguarded attempt (no
   -- verified guard cookie) is never allowed, full stop -- proven here,
   -- not left to a hand-written "if Cookie /= """" then ..." that could
   -- silently fall through to a shared fallback budget the way the
   -- earlier no-cookie tier did (one attacker's failed attempts, having
   -- no cookie of their own to be scoped to, could lock every other
   -- caller out of logging in at all). A Guarded attempt is governed
   -- entirely by its own cookie-scoped counter.
   function Login_Gate_Decision
     (Tier          : Request_Tier;
      Tier2_Allowed : Boolean) return Boolean
     with
       Global => null,
       Pre    => Tier /= Authenticated,
       Post   =>
         Login_Gate_Decision'Result = (Tier = Guarded and then Tier2_Allowed);

end Stabbypossum_Rate_Limit_Helpers;
