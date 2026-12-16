with Ada.Text_IO;

with Dasyure_RSA_Verification;

procedure Dasyure_RSA_Verification_Selftest is
begin
   if not Dasyure_RSA_Verification.Resource_Lifetime_Selftest then
      raise Program_Error with "RSA verification resource lifetime failed";
   end if;
   Ada.Text_IO.Put_Line ("rsa verification resource selftest: PASS");
end Dasyure_RSA_Verification_Selftest;
