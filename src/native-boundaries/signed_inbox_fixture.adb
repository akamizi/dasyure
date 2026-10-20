with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;
with Stabbypossum_Actor;
with Stabbypossum_JSON;
with Stabbypossum_S2S_HTTP;
procedure Signed_Inbox_Fixture is
   Config : constant Stabbypossum_Server_Config.Server_Config :=
     Stabbypossum_Server_Config.Load (Ada.Command_Line.Argument (1));
   User : Stabbypossum_Storage.User;
   Result : Stabbypossum_JSON.Value;
   Payload : Unbounded_String;
begin
   pragma Assert (Stabbypossum_Storage.Open_User (Config, "tester", User));
   Payload := To_Unbounded_String
     ("{""@context"":""https://www.w3.org/ns/activitystreams"",""type"":""Create"",""id"":"""
      & To_String (User.Actor) & "/native-s2s-test/Create"",""actor"":"""
      & To_String (User.Actor) & """,""to"":[""https://www.w3.org/ns/activitystreams#Public""],"
      & """object"":{""type"":""Note"",""id"":""" & To_String (User.Actor)
      & "/native-s2s-test"",""attributedTo"":""" & To_String (User.Actor)
      & """,""content"":""Signed native HTTP test à"",""to"":[""https://www.w3.org/ns/activitystreams#Public""]}}");
   Result := Stabbypossum_S2S_HTTP.Sign_Payload
     (Config, User, "POST", To_String (Config.Baseurl) & "/inbox", To_String (Payload));
   Stabbypossum_JSON.Set_Field (Result, "payload", To_String (Payload));
   Ada.Text_IO.Put_Line (Stabbypossum_JSON.Write (Result));
end Signed_Inbox_Fixture;
