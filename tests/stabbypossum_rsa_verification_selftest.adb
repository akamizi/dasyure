with Ada.Text_IO;

with Stabbypossum_RSA_Verification;

procedure Stabbypossum_RSA_Verification_Selftest is
begin
   if not Stabbypossum_RSA_Verification.Resource_Lifetime_Selftest then
      raise Program_Error with "RSA verification resource lifetime failed";
   end if;
   Ada.Text_IO.Put_Line ("rsa verification resource selftest: PASS");
end Stabbypossum_RSA_Verification_Selftest;
