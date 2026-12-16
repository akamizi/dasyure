with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Dasyure_Server_Config;
with Dasyure_Storage;
with Dasyure_Actor;
with Dasyure_JSON;
with Dasyure_S2S_HTTP;
procedure Signed_Inbox_Fixture is
   Config : constant Dasyure_Server_Config.Server_Config :=
     Dasyure_Server_Config.Load (Ada.Command_Line.Argument (1));
   User : Dasyure_Storage.User;
   Result : Dasyure_JSON.Value;
   Payload : Unbounded_String;
begin
   pragma Assert (Dasyure_Storage.Open_User (Config, "tester", User));
   Payload := To_Unbounded_String
     ("{""@context"":""https://www.w3.org/ns/activitystreams"",""type"":""Create"",""id"":"""
      & To_String (User.Actor) & "/native-s2s-test/Create"",""actor"":"""
      & To_String (User.Actor) & """,""to"":[""https://www.w3.org/ns/activitystreams#Public""],"
      & """object"":{""type"":""Note"",""id"":""" & To_String (User.Actor)
      & "/native-s2s-test"",""attributedTo"":""" & To_String (User.Actor)
      & """,""content"":""Signed native HTTP test à"",""to"":[""https://www.w3.org/ns/activitystreams#Public""]}}");
   Result := Dasyure_S2S_HTTP.Sign_Payload
     (Config, User, "POST", To_String (Config.Baseurl) & "/inbox", To_String (Payload));
   Dasyure_JSON.Set_Field (Result, "payload", To_String (Payload));
   Ada.Text_IO.Put_Line (Dasyure_JSON.Write (Result));
end Signed_Inbox_Fixture;
