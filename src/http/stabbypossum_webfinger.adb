with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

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
        & "{""rel"":""http://ostatus.org/schema/1.0/subscribe"","
        & """template"":"
        & JSON_String
          ("https://" & Canonical_Host
           & "/authorize_interaction?uri={uri}")
        & "},"
        & "{""rel"":""https://w3id.org/fep/3b86/Create"","
        & """template"":"
        & JSON_String
          ("https://" & Canonical_Host & "/share?text={content}")
        & "},"
        & "{""rel"":""https://w3id.org/fep/3b86/Object"","
        & """template"":" & JSON_String
          ("https://" & Canonical_Host
           & "/authorize_interaction?uri={object}") & "}"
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
           ("application/jrd+json", To_String (Payload));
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
