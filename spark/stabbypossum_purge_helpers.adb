package body Stabbypossum_Purge_Helpers
  with SPARK_Mode
is
   function Retain_Object (Probe : Reference_Probe) return Boolean is
     (Probe /= Reference_Absent);

   function Decide_Membership (Age : Age_Probe) return Membership_Action is
     (case Age is
        when Age_Fresh         => Keep_Membership,
        when Age_Expired       => Delete_Membership,
        when Age_Indeterminate => Abort_Purge);

   function Successor_Order_Key (Value : String) return String is
   begin
      return Stabbypossum_Local_Delivery_Helpers.Successor_Order_Key (Value);
   end Successor_Order_Key;
end Stabbypossum_Purge_Helpers;
