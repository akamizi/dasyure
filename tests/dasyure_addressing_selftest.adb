--  The one test of "addressed to the public" the modules share: the
--  address alone, in a list, as an object's id, in to or cc, whole or in
--  the short forms ActivityPub allows; nothing when the field is missing,
--  names someone else, or the message is no object.

with Ada.Command_Line;
with Ada.Text_IO;

with Dasyure_Addressing;
with Dasyure_JSON;

procedure Dasyure_Addressing_Selftest is
   P : constant String := Dasyure_Addressing.Public_Address;
   Failures : Natural := 0;

   procedure Check (Text : String; Public, Public_To : Boolean) is
      Message : constant Dasyure_JSON.Value := Dasyure_JSON.Read (Text);
   begin
      if Dasyure_Addressing.Is_Public (Message) /= Public
        or else Dasyure_Addressing.Is_Public_To (Message) /= Public_To
      then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Text);
      end if;
   end Check;

   procedure Check_Name (Name : String) is
   begin
      Check ("{""to"":""" & Name & """}", True, True);
      Check ("{""to"":[""https://a.example/x"",""" & Name & """]}", True, True);
      Check ("{""cc"":""" & Name & """}", True, False);
      Check ("{""cc"":[""" & Name & """,""https://a.example/x""]}", True, False);
      Check ("{""to"":[""https://a.example/x""],""cc"":[""" & Name & """]}",
             True, False);
      Check ("{""to"":[{""id"":""" & Name & """}]}", True, True);
      Check ("{""to"":{""id"":""" & Name & """}}", True, True);
      Check ("{""to"":""" & Name & "x""}", False, False);
      Check ("{""to"":[[""" & Name & """]]}", False, False);
      Check ("{""bto"":""" & Name & """}", False, False);
      Check ("[""" & Name & """]", False, False);
   end Check_Name;
begin
   Check_Name (P);
   --  Ghost writes the first; the ActivityPub recommendation (5.6) allows
   --  both.
   Check_Name ("as:Public");
   Check_Name ("Public");
   Check ("{""to"":[""https://a.example/followers""]}", False, False);
   Check ("{""to"":""as:public""}", False, False);
   Check ("{""to"":""""}", False, False);
   Check ("{""to"":null,""cc"":[]}", False, False);
   Check ("{""to"":[{""id"":7},{},null,3]}", False, False);
   Check ("{}", False, False);
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("ok addressing");
   end if;
end Dasyure_Addressing_Selftest;
