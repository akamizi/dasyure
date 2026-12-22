with Ada.Command_Line;
with Ada.Text_IO;

with Dasyure_Inbound_Signature_Helpers;

procedure Dasyure_Inbound_Signature_Helpers_Selftest is
   use Dasyure_Inbound_Signature_Helpers;

   Failures : Natural := 0;

   procedure Check (Name : String; Passed : Boolean) is
   begin
      if not Passed then
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failures := Failures + 1;
      end if;
   end Check;
begin
   Check ("same host",
          Same_Origin ("https://a.example/users/x/notes/1",
                       "https://a.example/users/x"));
   Check ("case of scheme and host does not matter",
          Same_Origin ("HTTPS://A.Example/1", "https://a.example/x"));
   Check ("a query right after the host",
          Same_Origin ("https://a.example?id=1", "https://a.example/x"));
   Check ("another host",
          not Same_Origin ("https://b.example/1", "https://a.example/x"));
   Check ("a host that only begins the same",
          not Same_Origin ("https://a.example.evil/1", "https://a.example/x"));
   Check ("user information is not the host",
          not Same_Origin ("https://a.example@evil.example/1",
                           "https://a.example/x"));
   Check ("another scheme",
          not Same_Origin ("http://a.example/1", "https://a.example/x"));
   Check ("another port",
          not Same_Origin ("https://a.example:444/1", "https://a.example/x"));
   Check ("no authority", not Same_Origin ("urn:x", "urn:x"));
   Check ("empty authority", not Same_Origin ("https:///1", "https:///1"));
   Check ("empty", not Same_Origin ("", ""));

   if Failures /= 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Inbound_Signature_Helpers_Selftest;
