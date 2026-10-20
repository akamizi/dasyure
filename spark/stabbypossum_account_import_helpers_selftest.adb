--  The lines of an uploaded account list, as Mastodon, GoToSocial and
--  a hand-edited file write them.
--
--    alr -n exec -- gprbuild -P application_tests.gpr \
--      stabbypossum_account_import_helpers_selftest.adb
--    bin/stabbypossum_account_import_helpers_selftest

with Ada.Text_IO;
with Ada.Command_Line;

with Stabbypossum_Account_Import_Helpers;
use Stabbypossum_Account_Import_Helpers;

procedure Stabbypossum_Account_Import_Helpers_Selftest is
   Failed : Natural := 0;

   procedure Check (Name : String; OK : Boolean) is
   begin
      if not OK then
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failed := Failed + 1;
      end if;
   end Check;
begin
   Check ("field 1", Field ("alice@example.org,true,false,", 1)
          = "alice@example.org");
   Check ("field 2", Field ("alice@example.org, false ,false,", 2) = "false");
   Check ("field past the end", Field ("alice@example.org", 2) = "");
   Check ("empty last field", Field ("a,b,", 3) = "");
   Check ("carriage return", Field ("alice@example.org" & ASCII.CR, 1)
          = "alice@example.org");

   Check ("handle", Valid_Account ("alice@example.org"));
   Check ("handle with @", Valid_Account ("@alice@example.org"));
   Check ("handle with port", Valid_Account ("alice@example.org:8443"));
   Check ("handle of @", Handle ("@alice@example.org") = "alice@example.org");
   Check ("actor url", Valid_Account ("https://example.org/users/alice"));
   Check ("plain http refused",
          not Valid_Account ("http://example.org/users/alice"));
   Check ("no host", not Valid_Account ("alice@"));
   Check ("no user", not Valid_Account ("@example.org"));
   Check ("bad host", not Valid_Account ("x@(8650*2870)"));
   Check ("space in user", not Valid_Account ("al ice@example.org"));
   Check ("empty", not Valid_Account (""));

   Check ("header", Classify ("Account address,Show boosts,Notify on new "
                              & "posts,Languages") = Header_Line);
   Check ("blank", Classify ("  " & ASCII.CR) = Blank_Line);
   Check ("account line", Classify ("alice@example.org,true,false,")
          = Account_Line);
   Check ("invalid line", Classify ("not an account") = Invalid_Line);
   Check ("overlong line",
          Classify ((1 .. Max_Line_Bytes + 1 => 'a')) = Invalid_Line);

   Check ("operations", Valid_Operation ("follow")
          and then Valid_Operation ("follow_limited")
          and then Valid_Operation ("mute")
          and then Valid_Operation ("block")
          and then not Valid_Operation ("unblock"));
   Check ("batch", Valid_Batch ("1790558074-0af3")
          and then not Valid_Batch ("../x")
          and then not Valid_Batch (""));

   if Failed = 0 then
      Ada.Text_IO.Put_Line ("account import helpers: ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Account_Import_Helpers_Selftest;
