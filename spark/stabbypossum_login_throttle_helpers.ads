package Stabbypossum_Login_Throttle_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Failures_Before_Lockout : constant Natural := 5;
   Lockout_Seconds             : constant Natural := 30;

   -- Pure lockout decision: given how many consecutive failures a login
   -- identifier has recorded and how long ago the most recent one was,
   -- decide whether another attempt may proceed. Every login surface
   -- (HTTP Basic, the OAuth password grant, the UI session login) shares
   -- this one decision so brute-forcing a password can't simply move to a
   -- different endpoint to dodge the limit.
   function Login_Attempt_Allowed
     (Failures                   : Natural;
      Seconds_Since_Last_Failure : Natural) return Boolean
     with
       Global => null,
       Post =>
         Login_Attempt_Allowed'Result =
           (Failures < Max_Failures_Before_Lockout
            or else Seconds_Since_Last_Failure >= Lockout_Seconds);

end Stabbypossum_Login_Throttle_Helpers;
