with Ada.Text_IO;
with Native_JSON; use Native_JSON;
with JSON_Limits;

procedure JSON_Selftest is
   protected Results is
      procedure Complete;
      procedure Fail;
      function Passed return Boolean;
   private
      Completed : Natural := 0;
      Failed : Boolean := False;
   end Results;
   protected body Results is
      procedure Complete is
      begin
         Completed := Completed + 1;
      end Complete;
      procedure Fail is
      begin
         Failed := True;
      end Fail;
      function Passed return Boolean is (Completed = 8 and then not Failed);
   end Results;
   procedure Expect
     (Input : String; Expected : Result; Capacity : Natural := 1_024;
      Budget : Allocation_Budget := 8_388_608)
   is
      Output : String (7 .. 6 + Capacity);
      Last : Natural;
      Status : Result;
   begin
      Normalize (Input, Output, Last, Status, Budget);
      pragma Assert (Status = Expected, Result'Image (Status));
      pragma Assert (Last <= Output'Length);
      if Status /= OK then
         pragma Assert (Last = 0);
         pragma Assert (for all Ch of Output => Ch = Character'Val (0));
      end if;
   end Expect;
   Output : String (1 .. 128);
   Last : Natural;
   Status : Result;
begin
   Expect ("{""a"":1,""b"":true}", OK);
   Expect ("[null,false,""a\u0000b"",9223372036854775807]", OK);
   Expect ("{""a"":1,""a"":2}", Invalid_JSON);
   Expect ("{""a"":1,""\u0061"":2}", Invalid_JSON);
   Expect ("[] junk", Invalid_JSON);
   Expect ("[", Invalid_JSON);
   Expect ("", Invalid_JSON);
   Expect ("[9223372036854775808]", Invalid_JSON);
   Expect ("[""" & Character'Val (255) & """]", Invalid_JSON);
   Expect ("true", Wrong_Root);
   Expect ("[]", Output_Limit, Capacity => 0);
   Expect ("{""a"":123}", Memory_Limit, Budget => 1);
   Expect (String'[1 .. 65 => '['] & String'[1 .. 65 => ']'], Depth_Limit);
   Expect (String'[1 .. JSON_Limits.Max_Input + 1 => ' '], Input_Limit);
   Normalize (" [ 9223372036854775807 ] ", Output, Last, Status);
   pragma Assert (Status = OK and then Output (1 .. Last) = "[9223372036854775807]");
   declare
      task type Client;
      task body Client is
      begin
         for Iteration in 1 .. 200 loop
            Expect ("{""client"":true}", OK, Budget => 65_536);
            Expect ("[", Invalid_JSON, Budget => 65_536);
         end loop;
         Results.Complete;
      exception
         when others => Results.Fail;
      end Client;
      Clients : array (1 .. 8) of Client;
   begin
      null;
   end;
   pragma Assert (Results.Passed, "concurrent client failure");
   Ada.Text_IO.Put_Line ("PASS JSON boundary and 3200 concurrent transactions");
end JSON_Selftest;
