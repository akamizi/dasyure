with Stabbypossum_Local_Delivery_Helpers;

package Stabbypossum_Purge_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Reference_Probe is
     (Reference_Found, Reference_Absent, Reference_Indeterminate);

   --  Object GC is fail closed: only a complete, definitive absence proof
   --  authorizes removal.  Corrupt or unavailable NFS state retains data.
   function Retain_Object (Probe : Reference_Probe) return Boolean
   with
     Global => null,
     Post =>
       Retain_Object'Result = (Probe /= Reference_Absent)
       and then
         (if not Retain_Object'Result then Probe = Reference_Absent);

   type Age_Probe is (Age_Fresh, Age_Expired, Age_Indeterminate);
   type Membership_Action is
     (Keep_Membership, Delete_Membership, Abort_Purge);

   function Decide_Membership (Age : Age_Probe) return Membership_Action
   with
     Global => null,
     Post =>
       (case Age is
          when Age_Fresh =>
             Decide_Membership'Result = Keep_Membership,
          when Age_Expired =>
             Decide_Membership'Result = Delete_Membership,
          when Age_Indeterminate =>
             Decide_Membership'Result = Abort_Purge);

   --  Return the smallest valid local-delivery order key greater than Value.
   --  The empty string is the fail-closed result at the global maximum.
   function Successor_Order_Key (Value : String) return String
   with
     Global => null,
     Pre => Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key (Value),
     Post =>
       (if Successor_Order_Key'Result /= "" then
          Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
            (Successor_Order_Key'Result)
          and then
            Stabbypossum_Local_Delivery_Helpers.Order_Key_Is_Later
              (Successor_Order_Key'Result, Value));
end Stabbypossum_Purge_Helpers;
