with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with Stabbypossum_HTTP_Parameters;
with Stabbypossum_JSON;
with Stabbypossum_Actor;
with Stabbypossum_HTTP_Messages;

with Stabbypossum_String_Helpers;
with Stabbypossum_URL_Helpers;
with Stabbypossum_Webfinger_Aliases;

package body Stabbypossum_Webfinger is
   use Ada.Strings.Unbounded;
   use Stabbypossum_String_Helpers;

   function Trim_At (Value : String) return String is
   begin
      return Ada.Strings.Fixed.Trim (Value, Ada.Strings.Both);
   end Trim_At;

   function Split_Account
     (Resource : String;
      UID      : out Unbounded_String;
      Host     : out Unbounded_String) return Boolean
   is
   begin
      if Resource'Length = 0
        or else Resource'Length >
          Stabbypossum_URL_Helpers.Max_Account_Resource_Length
        or else not Stabbypossum_URL_Helpers.Account_Split_Valid (Resource)
      then
         return False;
      end if;

      UID :=
        To_Unbounded_String (Stabbypossum_URL_Helpers.Account_Split_UID (Resource));
      Host :=
        To_Unbounded_String (Stabbypossum_URL_Helpers.Account_Split_Host (Resource));
      return True;
   end Split_Account;

   function JSON_String (Value : String) return String is
      Result : String (1 .. Value'Length * 2 + 2);
      Last   : Natural := 1;
   begin
      Result (Last) := '"';

      for Ch of Value loop
         Last := Last + 1;

         if Ch = '"' or else Ch = '\' then
            Result (Last) := '\';
            Last := Last + 1;
         end if;

         Result (Last) := Ch;
      end loop;

      Last := Last + 1;
      Result (Last) := '"';

      return Result (1 .. Last);
   end JSON_String;

   function Default_Avatar_URL
     (Config : Stabbypossum_Server_Config.Server_Config) return String is
   begin
      return To_String (Config.Baseurl)
        & "/static/stabbypossum/default-icon.png";
   end Default_Avatar_URL;

   --  FEP-3b86: where a page elsewhere sends a visitor to act from here.
   --  None of the pages depends on the account: each asks who the
   --  visitor is, so the same links serve every account and the
   --  instance itself.  A GET to any of them only asks; nothing is done
   --  until the visitor confirms, signed in.
   function Intent_Links (Canonical_Host : String) return String is
      Base : constant String := "https://" & Canonical_Host;
      Back : constant String := "&on-success={on-success}&on-cancel={on-cancel}";

      function Link (Rel, Template : String) return String is
        ("{""rel"":" & JSON_String (Rel)
         & ",""template"":" & JSON_String (Template) & "}");

      function Act (Activity, Action : String) return String is
        (Link ("https://w3id.org/fep/3b86/" & Activity,
               Base & "/authorize_interaction?action=" & Action
               & "&uri={object}" & Back));
   begin
      return Link ("http://ostatus.org/schema/1.0/subscribe",
                   Base & "/authorize_interaction?uri={uri}")
        & "," & Link ("https://w3id.org/fep/3b86/Create",
                      Base & "/share?text={content}&inReplyTo={inReplyTo}"
                      & Back)
        & "," & Act ("Follow", "Follow")
        & "," & Act ("Like", "Like")
        & "," & Act ("Announce", "Announce")
        & "," & Act ("Dislike", "Dislike")
        & "," & Link ("https://w3id.org/fep/3b86/Object",
                      Base & "/authorize_interaction?uri={object}");
   end Intent_Links;

   --  The instance itself, the "@application" of FEP-3b86: a site that
   --  knows only the server's name finds the same intents there.  It has
   --  no actor; the answer carries the links and nothing else.
   --  With an Application to name (FEP-d556), it is linked as the
   --  instance's actor.
   function Application_JRD (Host, Application : String) return String is
     ("{""subject"":" & JSON_String ("acct:" & Host & "@" & Host) & ","
      & """aliases"":[" & JSON_String ("https://" & Host & "/") & "],"
      & """links"":["
      & (if Application = "" then ""
         else "{""rel"":""self"",""type"":""application/activity+json"","
              & """href"":" & JSON_String (Application) & "},"
              & "{""rel"":""https://www.w3.org/ns/activitystreams#Service"","
              & """type"":""application/activity+json"","
              & """href"":" & JSON_String (Application) & "},")
      & Intent_Links (Host) & "]}");

   function JRD
     (Subject_UID   : String;
      Subject_Host  : String;
      Canonical_Host : String;
      Actor     : String;
      Actor_Alt : String;
      Avatar    : String) return String
   is
      Subject   : constant String :=
        "acct:" & Subject_UID & "@" & Subject_Host;
   begin
      return "{"
        & """aliases"":["
        & JSON_String (Actor)
        & ","
        & JSON_String (Actor_Alt)
        & "],"
        & """subject"":" & JSON_String (Subject) & ","
        & """links"":["
        & "{""rel"":""self"",""type"":""application/activity+json"",""href"":"
        & JSON_String (Actor) & "},"
        & "{""rel"":""self"",""type"":"
        & JSON_String
          ("application/ld+json; "
           & "profile=""https://www.w3.org/ns/activitystreams""")
        & ",""href"":" & JSON_String (Actor) & "},"
        & "{""rel"":""http://webfinger.net/rel/profile-page"","
        & """type"":""text/html"",""href"":" & JSON_String (Actor) & "},"
        & (if Avatar /= "" then
             "{""rel"":""http://webfinger.net/rel/avatar"",""type"":"
             & JSON_String (Media_Type_By_Ext (Avatar))
             & ",""href"":" & JSON_String (Avatar) & "},"
           else "")
        & Intent_Links (Canonical_Host)
        & "]}";
   end JRD;

   function Resource_User_Host
     (Resource : String;
      UID_Out  : out Unbounded_String;
      Host_Out : out Unbounded_String) return Boolean
   is
   begin
      if Resource'Length > Stabbypossum_URL_Helpers.Max_URL_Length then
         return False;
      end if;

      if Resource'Length > 0
        and then Stabbypossum_URL_Helpers.Resource_Is_URL_Form (Resource)
      then
         if not Stabbypossum_URL_Helpers.Resource_URL_Valid (Resource) then
            return False;
         end if;

         UID_Out :=
           To_Unbounded_String
             (Stabbypossum_URL_Helpers.Resource_URL_UID (Resource));
         Host_Out :=
           To_Unbounded_String
             (Stabbypossum_URL_Helpers.Resource_URL_Host (Resource));
         return True;
      end if;

      return Split_Account (Resource, UID_Out, Host_Out);
   end Resource_User_Host;

   --  RFC 7033 4.3, as FEP-d556 uses it: with one or more rel in the
   --  query, only the links of those relations; without, all of them.
   function Only_Rels
     (Request : Stabbypossum_HTTP_Request.Data;
      JRD     : String) return String
   is
      Params : constant Stabbypossum_HTTP_Parameters.List :=
        Stabbypossum_HTTP_Request.Parameters (Request);
      Whole  : Stabbypossum_JSON.Value;
      Kept   : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;

      function Asked (Rel : String) return Boolean is
         N : Positive := 1;
      begin
         loop
            declare
               One : constant String :=
                 Stabbypossum_HTTP_Parameters.Get (Params, "rel", N);
            begin
               if One = "" then
                  return False;
               elsif One = Rel then
                  return True;
               end if;
            end;
            N := N + 1;
         end loop;
      end Asked;
   begin
      if Stabbypossum_HTTP_Parameters.Get (Params, "rel") = "" then
         return JRD;
      end if;
      Whole := Stabbypossum_JSON.Read (JRD);
      declare
         Links : constant Stabbypossum_JSON.Value :=
           Stabbypossum_JSON.Field (Whole, "links");
      begin
         for Index in 1 .. Stabbypossum_JSON.Length (Links) loop
            declare
               Link : constant Stabbypossum_JSON.Value :=
                 Stabbypossum_JSON.Element (Links, Index);
               Rel  : constant String :=
                 (if Stabbypossum_JSON.Has_Field (Link, "rel")
                  then Stabbypossum_JSON.Get (Link, "rel") else "");
            begin
               if Asked (Rel) then
                  Stabbypossum_JSON.Append (Kept, Link);
               end if;
            end;
         end loop;
      end;
      Stabbypossum_JSON.Set_Field (Whole, "links", Kept);
      return Stabbypossum_JSON.Write (Whole);
   exception
      when others =>
         return JRD;
   end Only_Rels;

   function Handle
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config) return Stabbypossum_HTTP_Response.Data
   is
      Resource : constant String :=
        Trim_At (Stabbypossum_HTTP_Request.Parameter (Request, "resource"));
      Payload  : Stabbypossum_Storage.Text;
      Status   : Integer;
   begin
      Status := Local_JRD (Resource, Config, Payload);

      if Status = 200 then
         return Stabbypossum_HTTP_Response.Build
           ("application/jrd+json", Only_Rels (Request, To_String (Payload)));
      elsif Status = 400 then
         if Resource = "" then
            return Stabbypossum_HTTP_Response.Acknowledge
              (Stabbypossum_HTTP_Messages.S400, "missing resource" & ASCII.LF, "text/plain");
         else
            return Stabbypossum_HTTP_Response.Acknowledge
              (Stabbypossum_HTTP_Messages.S400, "bad resource" & ASCII.LF, "text/plain");
         end if;
      else
         return Stabbypossum_HTTP_Response.Acknowledge
           (Stabbypossum_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
      end if;
   end Handle;

   function Local_JRD
     (Resource : String;
      Config   : Stabbypossum_Server_Config.Server_Config;
      Payload  : out Stabbypossum_Storage.Text) return Integer
   is
      UID      : Unbounded_String;
      Host     : Unbounded_String;
      User     : Stabbypossum_Storage.User;
      Canonical : Boolean := False;
   begin
      Payload := Null_Unbounded_String;

      if Resource = "" then
         return 400;
      end if;

      declare
         Own : constant String := To_String (Config.Host);
      begin
         if Resource = "acct:" & Own & "@" & Own
           or else Resource = Own & "@" & Own
           or else Resource = "https://" & Own
           or else Resource = "https://" & Own & "/"
         then
            Payload := To_Unbounded_String
              (Application_JRD
                 (Own, Stabbypossum_Actor.Application_URL (Config)));
            return 200;
         end if;
      end;

      if not Resource_User_Host (Resource, UID, Host) then
         return 400;
      end if;

      Canonical := To_String (Host) = To_String (Config.Host)
        and then Stabbypossum_Storage.Open_User
          (Config, To_String (UID), User);

      if not Canonical then
         if Stabbypossum_URL_Helpers.Resource_Is_URL_Form (Resource)
           or else not Stabbypossum_Webfinger_Aliases.Resolve
             (Config, To_String (UID) & "@" & To_String (Host), User)
         then
            return 404;
         end if;
      end if;

      Payload := To_Unbounded_String
        (JRD
           (Subject_UID   => To_String (UID),
            Subject_Host  => To_String (Host),
            Canonical_Host => To_String (Config.Host),
            Actor     => To_String (User.Actor),
            Actor_Alt => To_String (User.Actor_Alt),
            Avatar    =>
              (if To_String (User.Avatar) /= ""
               then To_String (User.Avatar)
               else Default_Avatar_URL (Config))));
      return 200;
   end Local_JRD;
end Stabbypossum_Webfinger;
