with Ada.Text_IO;

with Dasyure_Purge_Helpers;

procedure Dasyure_Purge_Helpers_Selftest is
   use type Dasyure_Purge_Helpers.Membership_Action;
begin
   pragma Assert
     (not Dasyure_Purge_Helpers.Retain_Object
        (Dasyure_Purge_Helpers.Reference_Absent));
   pragma Assert
     (Dasyure_Purge_Helpers.Retain_Object
        (Dasyure_Purge_Helpers.Reference_Found));
   pragma Assert
     (Dasyure_Purge_Helpers.Retain_Object
        (Dasyure_Purge_Helpers.Reference_Indeterminate));

   pragma Assert
     (Dasyure_Purge_Helpers.Decide_Membership
        (Dasyure_Purge_Helpers.Age_Fresh) =
        Dasyure_Purge_Helpers.Keep_Membership);
   pragma Assert
     (Dasyure_Purge_Helpers.Decide_Membership
        (Dasyure_Purge_Helpers.Age_Expired) =
        Dasyure_Purge_Helpers.Delete_Membership);
   pragma Assert
     (Dasyure_Purge_Helpers.Decide_Membership
        (Dasyure_Purge_Helpers.Age_Indeterminate) =
        Dasyure_Purge_Helpers.Abort_Purge);

   pragma Assert
     (Dasyure_Purge_Helpers.Successor_Order_Key
        ("0000000000000000-000") = "0000000000000000-001");
   pragma Assert
     (Dasyure_Purge_Helpers.Successor_Order_Key
        ("0000000000000000-009") = "0000000000000000-00A");
   pragma Assert
     (Dasyure_Purge_Helpers.Successor_Order_Key
        ("0000000000000000-0FF") = "0000000000000000-100");
   pragma Assert
     (Dasyure_Purge_Helpers.Successor_Order_Key
        ("0000000000000000-FFF") = "0000000000000001-000");
   pragma Assert
     (Dasyure_Purge_Helpers.Successor_Order_Key
        ("9999999999999999-FFF") = "");

   Ada.Text_IO.Put_Line ("purge helper selftest: PASS");
end Dasyure_Purge_Helpers_Selftest;
