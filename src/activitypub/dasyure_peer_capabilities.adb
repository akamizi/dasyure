with Ada.Calendar;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Interfaces;

with Dasyure_Actor;
with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Log;
with Dasyure_S2S_HTTP;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Dasyure_Peer_Capabilities is

   Application_Rel : constant String :=
     "https://www.w3.org/ns/activitystreams#Application";
   Timeout  : constant Duration := 5.0;
   Keep_For : constant Long_Long_Integer := 86_400;

   function Now return Long_Long_Integer is
      use type Ada.Calendar.Time;
      Epoch : constant Ada.Calendar.Time := Ada.Calendar.Time_Of (1970, 1, 1);
   begin
      return Long_Long_Integer (Ada.Calendar.Clock - Epoch);
   end Now;

   --  "https://host:port" of an address, or "" when it has none.
   function Origin (URL : String) return String is
      Scheme_End : constant Natural := Ada.Strings.Fixed.Index (URL, "://");
      Slash      : Natural;
   begin
      if Scheme_End = 0 then
         return "";
      end if;
      Slash := Ada.Strings.Fixed.Index (URL, "/", Scheme_End + 3);
      return (if Slash = 0 then URL else URL (URL'First .. Slash - 1));
   end Origin;

   function Key (Base : String) return String is ("capabilities:" & Base);

   --  The RFC 9421 entry of an implements list, on the Application or on
   --  the generator an actor names.
   function Declares_RFC9421 (Object : Dasyure_JSON.Value) return Boolean is
      function Listed (List : Dasyure_JSON.Value) return Boolean is
      begin
         if Kind (List) /= Array_Value then
            return False;
         end if;
         for Index in 1 .. Length (List) loop
            if String_Field (Element (List, Index), "href")
              = Dasyure_Actor.RFC9421_Capability
            then
               return True;
            end if;
         end loop;
         return False;
      end Listed;
   begin
      return Listed (Field (Object, "implements"))
        or else Listed (Field (Field (Object, "generator"), "implements"));
   end Declares_RFC9421;

   --  The server's Application: NodeInfo first, then WebFinger.  Null
   --  when it names none, or none answers.
   function Application
     (Config : Dasyure_Server_Config.Server_Config;
      Signer : Dasyure_Storage.User;
      Base   : String) return Dasyure_JSON.Value
   is
      Actor : Dasyure_JSON.Value;

      function Fetched (URL : String) return Boolean is
        (URL /= ""
         and then Dasyure_S2S_HTTP.Actor_Request (Config, Signer, URL, Actor)
                    in 200 .. 299);
   begin
      declare
         Result : constant Dasyure_S2S_HTTP.HTTP_Result :=
           Dasyure_S2S_HTTP.Plain_Get_JSON
             (Base & "/.well-known/nodeinfo", Timeout => Timeout);
         Links : Dasyure_JSON.Value;
      begin
         if Result.Status in 200 .. 299 then
            Links := Field
              (Read (Ada.Strings.Unbounded.To_String (Result.Payload)), "links");
            if Kind (Links) = Array_Value then
               for Index in 1 .. Length (Links) loop
                  if String_Field (Element (Links, Index), "rel") = Application_Rel
                    and then Fetched (String_Field (Element (Links, Index), "href"))
                  then
                     return Actor;
                  end if;
               end loop;
            end if;
         end if;
      end;

      declare
         Host   : constant String :=
           Base (Ada.Strings.Fixed.Index (Base, "://") + 3 .. Base'Last);
         Found  : Dasyure_Storage.Text;
         WF_UID : Dasyure_Storage.Text;
      begin
         if Dasyure_S2S_HTTP.Webfinger_Request_Signed
              (Config, Signer, Host & "@" & Host, Found, WF_UID) in 200 .. 299
           and then Fetched (Ada.Strings.Unbounded.To_String (Found))
         then
            return Actor;
         end if;
      end;
      return Create_Null;
   exception
      when others =>
         return Create_Null;
   end Application;

   procedure Remember
     (Config : Dasyure_Server_Config.Server_Config;
      Base   : String;
      Yes    : Boolean;
      Since  : Long_Long_Integer)
   is
      Note : Dasyure_JSON.Value := Create_Object;
   begin
      Set_Field (Note, "id", Key (Base));
      Set_Field (Note, "rfc9421", Yes);
      Set_Field (Note, "checked", Create (Interfaces.Integer_64 (Since)));
      if not Dasyure_Storage.Overwrite_Object (Config, Key (Base), Note) then
         Dasyure_Log.Warn_XULF
           (Context => "s2s.capabilities",
            Event   => "not-kept",
            Reason  => "object-write-failed",
            File    => "src/activitypub/dasyure_peer_capabilities.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("origin", Base)
              & Dasyure_Log.Field ("retry", "next-delivery"),
            Required_Fields => "origin,retry");
      end if;
   end Remember;

   function Accepts_RFC9421
     (Config : Dasyure_Server_Config.Server_Config;
      Signer : Dasyure_Storage.User;
      URL    : String) return Boolean
   is
      Base : constant String := Origin (URL);
      Note : Dasyure_JSON.Value;
   begin
      if Base = "" then
         return False;
      end if;
      if Dasyure_Storage.Get_Object (Config, Key (Base), Note)
        and then Kind (Field (Note, "checked")) = Integer_Value
        and then Now - Long_Long_Integer'(Get (Field (Note, "checked")))
                 in 0 .. Keep_For
      then
         return Kind (Field (Note, "rfc9421")) = Boolean_Value
           and then Get (Field (Note, "rfc9421"));
      end if;
      declare
         Found : constant Dasyure_JSON.Value :=
           Application (Config, Signer, Base);
         Yes   : constant Boolean :=
           Kind (Found) = Object_Value and then Declares_RFC9421 (Found);
      begin
         Remember (Config, Base, Yes, Now);
         return Yes;
      end;
   exception
      when others =>
         return False;
   end Accepts_RFC9421;

   procedure Refused_RFC9421
     (Config : Dasyure_Server_Config.Server_Config;
      URL    : String)
   is
   begin
      if Origin (URL) /= "" then
         Remember (Config, Origin (URL), False, Now);
      end if;
   exception
      when others =>
         null;
   end Refused_RFC9421;

end Dasyure_Peer_Capabilities;
