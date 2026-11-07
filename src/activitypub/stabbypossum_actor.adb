with Ada.Directories;
with Ada.Strings.Unbounded;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;

with Stabbypossum_HTTP_Messages;

with Stabbypossum_JSON;

with Stabbypossum_ActivityPub_Boundary;
with Stabbypossum_ActivityPub_Helpers;
with Stabbypossum_Emoji_Content;
with Stabbypossum_FS;
with Stabbypossum_JSON_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Mental_Health;
with Stabbypossum_PEM_Boundary;
with Stabbypossum_PEM_Helpers;
with Stabbypossum_Request_Auth;
with Stabbypossum_String_Helpers;

with Stabbypossum_Version;

package body Stabbypossum_Actor is

   --  A form sends its lines ending in CR LF: the CR is as blank as
   --  a space, or it ends up at the end of a link.
   Line_Blanks : constant Ada.Strings.Maps.Character_Set :=
     Ada.Strings.Maps.To_Set (" " & ASCII.HT & ASCII.CR);
   use Ada.Strings.Unbounded;
   use Stabbypossum_String_Helpers;

   function Sanitized_Text (Value : String) return String is
      Max_JSON_Field : constant Natural := 8_192;
   begin
      if Value'Length <= Max_JSON_Field then
         return Stabbypossum_JSON_Helpers.JSON_Sanitize (Value);
      end if;

      return Stabbypossum_JSON_Helpers.JSON_Sanitize
        (Value (Value'First .. Value'First + Max_JSON_Field - 1));
   end Sanitized_Text;

   function HTML_String (Value : String) return String is
      Result : Unbounded_String;
   begin
      for Ch of Value loop
         case Ch is
            when '&' =>
               Append (Result, "&amp;");
            when '<' =>
               Append (Result, "&lt;");
            when '>' =>
               Append (Result, "&gt;");
            when '"' =>
               Append (Result, "&quot;");
            when ''' =>
               Append (Result, "&#39;");
            when others =>
               Append (Result, Ch);
         end case;
      end loop;

      return To_String (Result);
   end HTML_String;

   function Metadata_Attachment
     (Metadata : String) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      Result : Stabbypossum_JSON.Value := Create_Array;
      Pos    : Natural := Metadata'First;

      procedure Add_Line (Line : String) is
         Sep : constant Natural := Ada.Strings.Fixed.Index (Line, "=");
      begin
         if Sep = 0 then
            return;
         end if;

         declare
            Name : constant String :=
              Ada.Strings.Fixed.Trim
                (Line (Line'First .. Sep - 1), Line_Blanks, Line_Blanks);
            Raw_Value : constant String :=
              Ada.Strings.Fixed.Trim
                (Line (Sep + 1 .. Line'Last), Line_Blanks, Line_Blanks);
            Clean_Name : constant String :=
              Sanitized_Text (HTML_String (Name));
            Esc_Value : constant String :=
              Sanitized_Text (HTML_String (Raw_Value));
            Value : constant String :=
              (if Starts_With (Raw_Value, "https://")
                 or else Starts_With (Raw_Value, "http://")
               then "<a href=""" & Esc_Value & """ rel=""me"">"
                    & Esc_Value & "</a>"
               else Esc_Value);
         begin
            if Name = "" or else Raw_Value = "" then
               return;
            end if;

            declare
               Item : Stabbypossum_JSON.Value := Create_Object;
            begin
               Item := Stabbypossum_JSON.With_Field (Item, "type", Stabbypossum_JSON.Create (
                 "PropertyValue"));
               Stabbypossum_JSON.Set_Field (Item, "name", Clean_Name);
               Stabbypossum_JSON.Set_Field (Item, "value", Value);
               Append (Result, Item);
            end;
         end;
      end Add_Line;
   begin
      if Metadata = "" then
         return Result;
      end if;

      while Pos <= Metadata'Last loop
         declare
            LF : constant Natural := Ada.Strings.Fixed.Index
              (Metadata (Pos .. Metadata'Last), "" & ASCII.LF);
         begin
            if LF = 0 then
               Add_Line (Metadata (Pos .. Metadata'Last));
               exit;
            else
               Add_Line (Metadata (Pos .. LF - 1));
               Pos := LF + 1;
            end if;
         end;
      end loop;

      return Result;
   end Metadata_Attachment;

   function Numeric_Value (Value : String) return Long_Float is
   begin
      return Long_Float'Value (Value);
   exception
      when others =>
         return 0.0;
   end Numeric_Value;

   function JSON_File_Count (Dir : String) return Natural is
      Search : Stabbypossum_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Count  : Natural := 0;
   begin
      if not Stabbypossum_FS.Exists (Dir) then
         return 0;
      end if;

      Stabbypossum_FS.Start_Search
        (Search, Dir, "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);

      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Ent);
         declare
            Name : constant String :=
              Ada.Directories.Simple_Name
                (Ada.Directories.Full_Name (Ent));
         begin
            if Name'Length < 7
              or else Name (Name'Last - 6 .. Name'Last) /= "_a.json"
            then
               Count := Count + 1;
            end if;
         end;
      end loop;

      Stabbypossum_FS.End_Search (Search);
      return Count;
   exception
      when others =>
         if Stabbypossum_FS.More_Entries (Search) then
            Stabbypossum_FS.End_Search (Search);
         end if;

         return 0;
   end JSON_File_Count;

   function Default_Avatar_URL
     (Config : Stabbypossum_Server_Config.Server_Config) return String is
   begin
      return To_String (Config.Baseurl)
        & "/static/stabbypossum/default-icon.png";
   end Default_Avatar_URL;

   function Path_UID
     (Path   : String;
      Prefix : String;
      UID    : out Unbounded_String) return Boolean
   is
      Effective : Unbounded_String := To_Unbounded_String (Path);
   begin
      if Prefix /= "" then
         if not Starts_With (Path, Prefix & "/") then
            return False;
         end if;

         Effective := To_Unbounded_String
           (Path (Path'First + Prefix'Length .. Path'Last));
      end if;

      declare
         Value : constant String := To_String (Effective);
      begin
         if Value'Length < 2 or else Value (Value'First) /= '/' then
            return False;
         end if;

         for Index in Value'First + 1 .. Value'Last loop
            if Value (Index) = '/' then
               return False;
            end if;
         end loop;

         UID := To_Unbounded_String (Value (Value'First + 1 .. Value'Last));
         return True;
      end;
   end Path_UID;

   --  FEP-844e: only what cannot be told from the objects.  This server
   --  verifies RFC 9421 signatures as well as the older draft-cavage
   --  ones, so a peer that reads this can sign its deliveries here the
   --  newer way from the first try.
   function Implements_List return Stabbypossum_JSON.Value is
      Implements : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      Signatures : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Signatures, "href", RFC9421_Capability);
      Stabbypossum_JSON.Set_Field
        (Signatures, "name", "RFC-9421: HTTP Message Signatures");
      Stabbypossum_JSON.Append (Implements, Signatures);
      return Implements;
   end Implements_List;

   function Implements_Term return Stabbypossum_JSON.Value is
      Terms : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
   begin
      Stabbypossum_JSON.Set_Field
        (Terms, "implements", "https://w3id.org/fep/844e#implements");
      Stabbypossum_JSON.Set_Field
        (Terms, "indexable", "http://joinmastodon.org/ns#indexable");
      return Terms;
   end Implements_Term;

   K_Context  : aliased constant String := "@context";
   K_ID       : aliased constant String := "id";
   K_Type     : aliased constant String := "type";
   K_Username : aliased constant String := "preferredUsername";
   K_Inbox    : aliased constant String := "inbox";
   K_Outbox   : aliased constant String := "outbox";
   K_Key      : aliased constant String := "publicKey";
   Key_Only_Fields : constant array (1 .. 7) of access constant String :=
     [K_Context'Access, K_ID'Access, K_Type'Access, K_Username'Access,
      K_Inbox'Access, K_Outbox'Access, K_Key'Access];

   function Application_URL
     (Config : Stabbypossum_Server_Config.Server_Config) return String
   is
      Holder : Stabbypossum_Storage.User;
   begin
      if Stabbypossum_Storage.Open_User (Config, "actor", Holder) then
         return "";
      end if;
      return Ada.Strings.Unbounded.To_String (Config.Baseurl) & "/actor";
   end Application_URL;

   function Application_Signer
     (Config : Stabbypossum_Server_Config.Server_Config;
      Signer : out Stabbypossum_Storage.User) return Boolean
   is
      use Ada.Strings.Unbounded;
      URL : constant String := Application_URL (Config);
      Key : constant String := Stabbypossum_Storage.Instance_Public_Key (Config);
   begin
      Signer := (others => <>);
      if URL = "" or else Key = "" then
         return False;
      end if;
      Signer.UID := To_Unbounded_String (Stabbypossum_Storage.Instance_Key_ID);
      Signer.Name := Config.Host;
      Signer.Actor := To_Unbounded_String (URL);
      Signer.Public_Key_Pem := To_Unbounded_String (Key);
      Signer.Basedir := To_Unbounded_String
        (Ada.Directories.Compose
           (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
            Stabbypossum_Storage.Instance_Key_ID));
      return True;
   end Application_Signer;

   function Application_JSON
     (Config : Stabbypossum_Server_Config.Server_Config) return String
   is
      URL     : constant String := Application_URL (Config);
      Base    : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Baseurl);
      Result  : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
      Context : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
   begin
      if URL = "" then
         return "";
      end if;
      Stabbypossum_JSON.Append
        (Context, Stabbypossum_JSON.Create ("https://www.w3.org/ns/activitystreams"));
      Stabbypossum_JSON.Append (Context, Implements_Term);
      Stabbypossum_JSON.Set_Field (Result, "@context", Context);
      Stabbypossum_JSON.Set_Field (Result, "id", URL);
      Stabbypossum_JSON.Set_Field (Result, "type", "Application");
      Stabbypossum_JSON.Set_Field
        (Result, "preferredUsername",
         Ada.Strings.Unbounded.To_String (Config.Host));
      Stabbypossum_JSON.Set_Field
        (Result, "name", Stabbypossum_Version.NodeInfo_Product_Name);
      Stabbypossum_JSON.Set_Field (Result, "url", Base & "/");
      Stabbypossum_JSON.Set_Field (Result, "inbox", Base & "/inbox");
      Stabbypossum_JSON.Set_Field (Result, "outbox", URL & "/outbox");
      Stabbypossum_JSON.Set_Field (Result, "implements", Implements_List);
      declare
         Key : constant String := Stabbypossum_Storage.Instance_Public_Key (Config);
         Public_Key : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
      begin
         if Key /= "" then
            Stabbypossum_JSON.Set_Field (Public_Key, "id", URL & "#main-key");
            Stabbypossum_JSON.Set_Field (Public_Key, "owner", URL);
            Stabbypossum_JSON.Set_Field (Public_Key, "publicKeyPem", Key);
            Stabbypossum_JSON.Set_Field (Result, "publicKey", Public_Key);
         end if;
      end;
      return Stabbypossum_JSON.Write (Result);
   end Application_JSON;

   function Application_Outbox_JSON
     (Config : Stabbypossum_Server_Config.Server_Config) return String
   is
      URL : constant String := Application_URL (Config);
   begin
      if URL = "" then
         return "";
      end if;
      return "{""@context"":""https://www.w3.org/ns/activitystreams"","
        & """id"":""" & URL & "/outbox"",""type"":""OrderedCollection"","
        & """totalItems"":0,""orderedItems"":[]}";
   end Application_Outbox_JSON;

   function Actor_JSON
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      Viewer_UID : String := "") return String
   is
      use Stabbypossum_JSON;
      Actor : constant String := To_String (User.Actor);
      UID   : constant String := To_String (User.UID);
      Host  : constant String := To_String (Config.Host);
      Avatar : constant String :=
        (if To_String (User.Avatar) /= ""
         then To_String (User.Avatar)
         else Default_Avatar_URL (Config));
      Header : constant String := To_String (User.Header);
      Metadata : constant String := To_String (User.Metadata);
      Alias : constant String := To_String (User.Alias);
      Latitude : constant String := To_String (User.Latitude);
      Longitude : constant String := To_String (User.Longitude);
      Baseurl : constant String := To_String (Config.Baseurl);
      Real_Following_Count : constant Natural :=
        JSON_File_Count
          (Ada.Directories.Compose (To_String (User.Basedir), "following"));
      Real_Followers_Count : constant Natural :=
        JSON_File_Count
          (Ada.Directories.Compose (To_String (User.Basedir), "followers"));
      Following_Count : constant Natural :=
        Stabbypossum_Mental_Health.Visible_Contact_Count
          (Viewer_UID, Real_Following_Count);
      Followers_Count : constant Natural :=
        Stabbypossum_Mental_Health.Visible_Contact_Count
          (Viewer_UID, Real_Followers_Count);
      --  ActivityPub identity metadata must remain stable across fetches.
      --  Synthetic join dates belong only to presentation/API projections:
      --  publishing a new random Actor date on every anonymous dereference can
      --  make remote servers treat the identity as malformed or continuously
      --  changing.
      Published : constant String := To_String (User.Published);
      Actor_Type : constant String :=
        (if User.Bot then "Service"
         elsif UID = "relay" then "Application"
         else "Person");
      Result      : Stabbypossum_JSON.Value := Create_Object;
      Context : Stabbypossum_JSON.Value := Create_Array;
      Tags        : Stabbypossum_JSON.Value := Create_Array;
      Icon        : Stabbypossum_JSON.Value := Create_Object;
      Key         : Stabbypossum_JSON.Value := Create_Object;
      Attachments : constant Stabbypossum_JSON.Value := Metadata_Attachment (Metadata);
      Public_Key  : Unbounded_String;
      PEM_Check   : constant Stabbypossum_PEM_Helpers.PEM_Check_Result :=
        Stabbypossum_PEM_Boundary.Normalize_Public_Key_PEM
          (To_String (User.Public_Key_Pem), Public_Key);
   begin
      if not Stabbypossum_PEM_Helpers.PEM_Accepted (PEM_Check) then
         Stabbypossum_Log.Error_XULF
           (Context => "activitypub.actor",
            Event   => "pem-check-failed",
            Reason  => "pem-invalid",
            File    => "src/activitypub/stabbypossum_actor.adb",
            Line    => 276,
            Extra   =>
              Stabbypossum_Log.Field
                ("status",
                 Stabbypossum_PEM_Helpers.PEM_Check_Status'Image
                   (PEM_Check.Status))
              & Stabbypossum_Log.Field ("actor", Actor));
         return "{}";
      end if;

      Append (Context, Create ("https://www.w3.org/ns/activitystreams"));
      Append (Context, Create ("https://w3id.org/security/v1"));
      --  The one term the two documents above lack, defined here so a
      --  reader has no third document to fetch.
      Append (Context, Implements_Term);
      Stabbypossum_JSON.Set_Field (Result, "@context", Context);
      Stabbypossum_JSON.Set_Field (Result, "id", Actor);
      Stabbypossum_JSON.Set_Field (Result, "type", Actor_Type);
      Stabbypossum_JSON.Set_Field (Result, "url", Actor);
      Stabbypossum_JSON.Set_Field (Result, "name",
         Stabbypossum_Emoji_Content.Apply_Emojis
           (Config, Sanitized_Text (To_String (User.Name)), Tags));
      Stabbypossum_JSON.Set_Field (Result, "preferredUsername", UID);
      Stabbypossum_JSON.Set_Field (Result, "published", Published);
      Stabbypossum_JSON.Set_Field (Result, "summary", Sanitized_Text (To_String (User.Bio)));
      Stabbypossum_JSON.Set_Field (Result, "tag", Tags);

      --  FEP-844e: what this server implements, for a peer to read here
      --  as well as on the instance's own Application.
      declare
         Generator : Stabbypossum_JSON.Value := Create_Object;
      begin
         Stabbypossum_JSON.Set_Field (Generator, "type", "Application");
         Stabbypossum_JSON.Set_Field
           (Generator, "name", Stabbypossum_Version.NodeInfo_Product_Name);
         Stabbypossum_JSON.Set_Field (Generator, "implements", Implements_List);
         Stabbypossum_JSON.Set_Field (Result, "generator", Generator);
      end;

      Icon := Stabbypossum_JSON.With_Field (Icon, "type", Stabbypossum_JSON.Create ("Image"));
      Stabbypossum_JSON.Set_Field (Icon, "mediaType", Media_Type_By_Ext (Avatar));
      Stabbypossum_JSON.Set_Field (Icon, "url", Sanitized_Text (Avatar));
      Stabbypossum_JSON.Set_Field (Result, "icon", Icon);

      if Header /= "" then
         declare
            Image : Stabbypossum_JSON.Value := Create_Object;
         begin
            Image := Stabbypossum_JSON.With_Field (Image, "type", Stabbypossum_JSON.Create ("Image"));
            Stabbypossum_JSON.Set_Field (Image, "mediaType", Media_Type_By_Ext (Header));
            Stabbypossum_JSON.Set_Field (Image, "url", Sanitized_Text (Header));
            Stabbypossum_JSON.Set_Field (Result, "image", Image);
         end;
      end if;

      if Length (Attachments) > 0 then
         Stabbypossum_JSON.Set_Field (Result, "attachment", Attachments);
      end if;

      if Alias /= "" then
         declare
            Also_Known_As : Stabbypossum_JSON.Value := Create_Array;
         begin
            Append (Also_Known_As, Create (Sanitized_Text (Alias)));
            Stabbypossum_JSON.Set_Field (Result, "alsoKnownAs", Also_Known_As);
         end;
      end if;

      --  FEP-5feb: whether other servers may index the public posts.
      Stabbypossum_JSON.Set_Field (Result, "indexable", User.Indexable);

      --  FEP-7628: where this account went; it is read-only from then.
      if Length (User.Moved_To) > 0 then
         Stabbypossum_JSON.Set_Field
           (Result, "movedTo", Sanitized_Text (To_String (User.Moved_To)));
      end if;

      if Latitude /= "" and then Longitude /= "" then
         declare
            Location : Stabbypossum_JSON.Value := Create_Object;
         begin
            Location := Stabbypossum_JSON.With_Field (Location, "type", Stabbypossum_JSON.Create ("Place"));
            Stabbypossum_JSON.Set_Field (Location, "actor", Actor);
            Location := Stabbypossum_JSON.With_Field (Location, "name", Stabbypossum_JSON.Create ("Home"));
            Stabbypossum_JSON.Set_Field
              (Location, "latitude", Numeric_Value (Latitude));
            Stabbypossum_JSON.Set_Field
              (Location, "longitude", Numeric_Value (Longitude));
            Stabbypossum_JSON.Set_Field (Result, "location", Location);
         end;
      end if;

      if Config.Shared_Inboxes or else UID = "relay" then
         declare
            Endpoints : Stabbypossum_JSON.Value := Create_Object;
         begin
            Stabbypossum_JSON.Set_Field (Endpoints, "sharedInbox", Baseurl & "/shared-inbox");
            Stabbypossum_JSON.Set_Field (Result, "endpoints", Endpoints);
         end;
      end if;

      Stabbypossum_JSON.Set_Field (Result, "inbox", Actor & "/inbox");
      Stabbypossum_JSON.Set_Field (Result, "outbox", Actor & "/outbox");
      Stabbypossum_JSON.Set_Field (Result, "followers", Actor & "/followers");
      Stabbypossum_JSON.Set_Field (Result, "following", Actor & "/following");
      Stabbypossum_JSON.Set_Field (Result, "featured", Actor & "/featured");

      Stabbypossum_JSON.Set_Field (Key, "id", Actor & "#main-key");
      Stabbypossum_JSON.Set_Field (Key, "owner", Actor);
      Stabbypossum_JSON.Set_Field (Key, "publicKeyPem", To_String (Public_Key));
      Stabbypossum_JSON.Set_Field (Result, "publicKey", Key);

      Stabbypossum_JSON.Set_Field (Result, "manuallyApprovesFollowers", User.Approve_Followers);

      Stabbypossum_JSON.Set_Field (Result, "following_count", Integer (Following_Count));
      Stabbypossum_JSON.Set_Field (Result, "followers_count", Integer (Followers_Count));

      Stabbypossum_JSON.Set_Field (Result, "webfinger", UID & "@" & Host);

      declare
         Payload : Unbounded_String;
         Check   :
           constant Stabbypossum_ActivityPub_Helpers.ActivityPub_Marshal_Result :=
           Stabbypossum_ActivityPub_Boundary.Marshal_Object
             (Result, "actor marshal", Payload);
      begin
         if Stabbypossum_ActivityPub_Helpers.ActivityPub_Marshal_Accepted
           (Check)
         then
            return To_String (Payload);
         end if;

         Stabbypossum_Log.Error_XULF
           (Context => "activitypub.actor",
            Event   => "json-roundtrip-failed",
            Reason  => "json-roundtrip-failed",
            File    => "src/activitypub/stabbypossum_actor.adb",
            Line    => 390,
            Extra   =>
              Stabbypossum_Log.Field
                ("status",
                 Stabbypossum_ActivityPub_Helpers.ActivityPub_Marshal_Status'Image
                   (Check.Status))
              & Stabbypossum_Log.Field ("actor", Actor));
         return "{}";
      end;
   end Actor_JSON;

   function Key_Only_JSON
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config) return String
   is
      Whole  : constant Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Read (Actor_JSON (User, Config));
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
   begin
      for Name of Key_Only_Fields loop
         if Stabbypossum_JSON.Has_Field (Whole, Name.all) then
            Stabbypossum_JSON.Set_Field
              (Result, Name.all, Stabbypossum_JSON.Field (Whole, Name.all));
         end if;
      end loop;
      return Stabbypossum_JSON.Write (Result);
   end Key_Only_JSON;

   function Handle
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data
   is
      UID  : Unbounded_String;
      User : Stabbypossum_Storage.User;
      Viewer_UID : constant String :=
        Stabbypossum_Request_Auth.Authenticated_UID (Request, Config);
   begin
      if not Path_UID
        (Stabbypossum_HTTP_Request.URI (Request), To_String (Config.Prefix), UID)
      then
         return Stabbypossum_HTTP_Response.Acknowledge
           (Stabbypossum_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
      end if;

      if not Stabbypossum_Storage.Open_User (Config, To_String (UID), User) then
         return Stabbypossum_HTTP_Response.Acknowledge
           (Stabbypossum_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
      end if;

      declare
         Payload : constant String := Actor_JSON (User, Config, Viewer_UID);
         Authenticated_View : constant Boolean :=
           Stabbypossum_Mental_Health.Is_Authenticated (Viewer_UID);
      begin
         Stabbypossum_Log.Debug_XULF
           (Context => "activitypub.actor",
            Event   => "contact-metrics-rendered",
            Reason  =>
              (if Authenticated_View
               then "authenticated-real-metrics"
               else "anonymous-synthetic-metrics"),
            File    => "src/activitypub/stabbypossum_actor.adb",
            Line    => 1,
            Site    => "xulf-c2f93b21-d01c-48b3-b67b-97662e8b79ee",
            Extra   =>
              Stabbypossum_Log.Field ("actor", To_String (User.Actor))
              & Stabbypossum_Log.Field
                  ("viewer_uid", (if Viewer_UID = "" then "n/a" else Viewer_UID))
              & Stabbypossum_Log.Field
                  ("identity_visibility", "hidden")
              & Stabbypossum_Log.Field
                  ("metric_visibility",
                   (if Authenticated_View
                    then "real"
                    else "synthetic")),
            Required_Fields =>
              "actor,viewer_uid,identity_visibility,metric_visibility");

         if not Authenticated_View then
            begin
               declare
                  Ignored : constant Boolean :=
                    Stabbypossum_Storage.Overwrite_Object
                      (Config,
                       To_String (User.Actor),
                       Stabbypossum_JSON.Read (Payload));
               begin
                  null;
               end;
            exception
               when others =>
                  null;
            end;
         end if;

         return Stabbypossum_HTTP_Response.Build
           ("application/ld+json; "
            & "profile=""https://www.w3.org/ns/activitystreams""",
            Payload);
      end;
   end Handle;
end Stabbypossum_Actor;
