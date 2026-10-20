package body Stabbypossum_Login_Throttle_Helpers
  with SPARK_Mode
is
   function Login_Attempt_Allowed
     (Failures                   : Natural;
      Seconds_Since_Last_Failure : Natural) return Boolean is
   begin
      return Failures < Max_Failures_Before_Lockout
        or else Seconds_Since_Last_Failure >= Lockout_Seconds;
   end Login_Attempt_Allowed;

end Stabbypossum_Login_Throttle_Helpers;
