package body Stabbypossum_Rate_Limit_Helpers
  with SPARK_Mode
is
   function Attempt_Allowed
     (Failures                   : Natural;
      Seconds_Since_Last_Failure : Natural;
      Max_Failures                : Positive;
      Lockout_Seconds              : Positive) return Boolean is
   begin
      return Failures < Max_Failures
        or else Seconds_Since_Last_Failure >= Lockout_Seconds;
   end Attempt_Allowed;

   function Classify_Tier
     (Has_Valid_Token  : Boolean;
      Has_Guard_Cookie : Boolean) return Request_Tier is
   begin
      if Has_Valid_Token then
         return Authenticated;
      elsif Has_Guard_Cookie then
         return Guarded;
      else
         return Unguarded;
      end if;
   end Classify_Tier;

   function Login_Gate_Decision
     (Tier          : Request_Tier;
      Tier2_Allowed : Boolean) return Boolean is
   begin
      return Tier = Guarded and then Tier2_Allowed;
   end Login_Gate_Decision;

end Stabbypossum_Rate_Limit_Helpers;
