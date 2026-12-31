with Ada.Calendar;
with Ada.Directories;
with Ada.Containers.Indefinite_Vectors;
with Ada.Characters.Handling;
with Ada.Strings.Fixed;
with Ada.Strings.Maps.Constants;
with Ada.Strings.Unbounded;
with Ada.Streams;

with Dasyure_Addressing;
with Dasyure_Remote_Policy_Gate;
with Dasyure_Remote_Policy;
with Dasyure_Inbound_Signature_Helpers;
with Dasyure_HTTP_Fields;
with Dasyure_HTTP_Messages;
with Dasyure_HTTP_Parameters;
with Dasyure_Base64;

with GNAT.SHA256;
with GNAT.MD5;
with Dasyure_JSON;

with Dasyure_Actor;
with Dasyure_ActivityPub_Helpers;
with Dasyure_Auth;
with Dasyure_Escaping_Helpers;
with Dasyure_Federated_View;
with Dasyure_FS;
with Dasyure_HTTP_In_Boundary;
with Dasyure_HTTP_In_Helpers;
with Dasyure_Inbound_Disposition_Helpers;
with Dasyure_JSON_Lexical_Boundary;
with Dasyure_Graph_Repair;
with Dasyure_Log;
with Dasyure_Stats;
with Dasyure_Local_Delivery;
with Dasyure_Local_Timeline_Query;
with Dasyure_Mental_Health;
with Dasyure_Path_Safety_Helpers;
with Dasyure_Queue;
with Dasyure_Queue_Publisher;
with Dasyure_Quote_Helpers;
with Dasyure_Quotes;
with Dasyure_Spool_IO.V2;
with Dasyure_Spool_Journal;
with Dasyure_Rate_Limit;
with Dasyure_Request_Auth;
with Dasyure_Followers_Sync;
with Dasyure_S2S_HTTP;
with Dasyure_Storage;
with Dasyure_String_Helpers;
with Dasyure_Thread_Backfill;
with Dasyure_UI_Panels;
with Dasyure_Instance_Health_Helpers;
with Dasyure_UI;
with Dasyure_URL_Helpers;
with Dasyure_Version;
with Dasyure_Webfinger_Aliases;

package body Dasyure_ActivityPub is
   use type Ada.Calendar.Time;
   use Ada.Strings.Unbounded;
   use Dasyure_String_Helpers;
   use type Ada.Streams.Stream_Element_Offset;
   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_ActivityPub_Helpers.Interaction_Action;
   use type Dasyure_Inbound_Disposition_Helpers.Terminal_Outcome;

   use type Dasyure_Inbound_Disposition_Helpers.Decision_Reason;
   use type Dasyure_Inbound_Disposition_Helpers.Audience_Class;
   use type Dasyure_JSON_Lexical_Boundary.Scan_Status;
   use type Dasyure_Queue.Inbound_Preflight_Result;
   use type Dasyure_S2S_HTTP.Signature_Verification_Result;

   subtype Inbound_Check_Result is
     Dasyure_HTTP_In_Helpers.Inbound_Check_Result;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type   => Positive,
      Element_Type => String);

   function Contains (Value, Needle : String) return Boolean is
   begin
      return Ada.Strings.Fixed.Index (Value, Needle) /= 0;
   end Contains;

   function Is_UI_Resource (Value : String) return Boolean is
   begin
      if Value = "" then
         return False;
      end if;

      for Ch of Value loop
         if not Ada.Characters.Handling.Is_Alphanumeric (Ch)
           and then Ch /= '-'
           and then Ch /= '_'
           and then Ch /= '.'
         then
            return False;
         end if;
      end loop;

      return True;
   end Is_UI_Resource;

   --  The path comes decoded: a letter of any alphabet but ours is bytes
   --  from 16#80# up.
   function Is_Hashtag (Value : String) return Boolean is
     (Value /= ""
      and then (for all Ch of Value =>
                  Character'Pos (Ch) >= 16#80#
                  or else Ada.Characters.Handling.Is_Alphanumeric (Ch)
                  or else Ch in '-' | '_' | '.'));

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
         elsif Ch = ASCII.LF then
            Result (Last) := '\';
            Last := Last + 1;
            Result (Last) := 'n';
            goto Continue;
         end if;

         Result (Last) := Ch;
         <<Continue>>
      end loop;

      Last := Last + 1;
      Result (Last) := '"';

      return Result (1 .. Last);
   end JSON_String;

   function Strip_Prefix (Path, Prefix : String) return String is
   begin
      if Prefix = "" then
         return Path;
      end if;

      if not Starts_With (Path, Prefix & "/") then
         return "";
      end if;

      return Path (Path'First + Prefix'Length .. Path'Last);
   end Strip_Prefix;

   function Split_User_Path
     (Path   : String;
      Prefix : String;
      UID    : out Unbounded_String;
      Rest   : out Unbounded_String) return Boolean
   is
      Effective : constant String := Strip_Prefix (Path, Prefix);
      Start     : Natural := Effective'First + 1;
      Slash     : Natural;
   begin
      UID := Null_Unbounded_String;
      Rest := Null_Unbounded_String;

      if Effective'Length < 2 or else Effective (Effective'First) /= '/' then
         return False;
      end if;

      if Effective'Length >= 8
        and then Effective (Effective'First .. Effective'First + 6)
          = "/users/"
      then
         Start := Effective'First + 7;
      end if;

      Slash := Ada.Strings.Fixed.Index
        (Effective (Start .. Effective'Last), "/");

      if Slash = 0 then
         UID := To_Unbounded_String
           (Effective (Start .. Effective'Last));
      else
         UID := To_Unbounded_String
           (Effective (Start .. Slash - 1));
         Rest := To_Unbounded_String
           (Effective (Slash + 1 .. Effective'Last));
      end if;

      return To_String (UID) /= "";
   end Split_User_Path;

   function JSON_File_Count (Dir : String) return Natural
     renames Dasyure_Actor.JSON_File_Count;

   function Collection_Actor (ID : String) return String is
      Slash : constant Natural :=
        Ada.Strings.Fixed.Index
          (Source  => ID,
           Pattern => "/",
           Going   => Ada.Strings.Backward);
   begin
      if Slash <= ID'First then
         return "";
      end if;

      return ID (ID'First .. Slash - 1);
   end Collection_Actor;

   function Ordered_Collection (ID : String; Total : Natural := 0)
      return String
   is
      Actor : constant String := Collection_Actor (ID);
   begin
      return "{"
        & """@context"":""https://www.w3.org/ns/activitystreams"","
        & """id"":" & JSON_String (ID) & ","
        & """type"":""OrderedCollection"","
        & """attributedTo"":" & JSON_String (Actor) & ","
        & """totalItems"":"
        & Ada.Strings.Fixed.Trim (Natural'Image (Total), Ada.Strings.Both)
        & "}";
   end Ordered_Collection;

   function Static_Media_Response
     (User : Dasyure_Storage.User;
      Name : String;
      URI  : String) return Dasyure_HTTP_Response.Data
   is
      Root : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "static");
      --  Compose raises Name_Error on a name with a '/', so the name is
      --  judged before it is joined to the root.
      Safe : constant Boolean :=
        Dasyure_Path_Safety_Helpers.Is_Safe_Static_Name (Name);
      Path : constant String :=
        (if Safe then Ada.Directories.Compose (Root, Name) else "");
   begin
      if not Safe or else not Dasyure_FS.Exists_Under (Root, Path) then
         Dasyure_Log.Debug_XULF
           (Context => "activitypub.static_media",
            Event   => "asset-rejected",
            Reason  =>
              (if not Safe
               then "unsafe-static-name"
               else "file-not-found-under-user-static-root"),
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1,
            Site    => "xulf-cfc75b4f-003e-4cb4-b5fc-03a4825a9935",
            Extra   =>
              Dasyure_Log.Field ("action", "read-user-static-media")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("uri", URI)
              & Dasyure_Log.Field ("name", Name)
              & Dasyure_Log.Field ("root", Root)
              & Dasyure_Log.Field ("file-path", Path)
              & Dasyure_Log.Field ("accepted", "false")
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,uri,name,root,file-path,accepted,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
      end if;

      declare
         --  Sent from disk by the HTTP layer, never read here: a
         --  media can be megabytes and a body copied by a handler task
         --  stays with that task.
         Size : constant Natural := Dasyure_FS.Served_Size (Path);
         Media_Type : constant String :=
           Dasyure_String_Helpers.Media_Type_By_Ext (Path);
      begin
         Dasyure_Log.Debug_XULF
           (Context => "activitypub.static_media",
            Event   => "asset-ready",
            Reason  => "file-found-under-user-static-root",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1,
            Site    => "xulf-48da353e-ac80-43a6-81ed-67e7484df143",
            Extra   =>
              Dasyure_Log.Field ("action", "read-user-static-media")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("uri", URI)
              & Dasyure_Log.Field ("name", Name)
              & Dasyure_Log.Field ("root", Root)
              & Dasyure_Log.Field ("file-path", Path)
              & Dasyure_Log.Field ("content-type", Media_Type)
              & Dasyure_Log.Field ("response-bytes", Size)
              & Dasyure_Log.Field ("accepted", "true")
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,uri,name,root,file-path,content-type,"
              & "response-bytes,accepted,retry");
         return Dasyure_HTTP_Response.Build_File (Media_Type, Path, Size);
      end;
   end Static_Media_Response;

   function Grave_Exists
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (Config.Basedir), "grave"),
           GNAT.MD5.Digest (UID));
   begin
      return Dasyure_FS.Exists (Path);
   end Grave_Exists;

   --  The grave holds the name and, for an account that moved, the
   --  account it moved to (FEP-7628).
   function Grave_Moved_To
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String
   is
      Base : constant String := To_String (Config.Basedir);
      Text : constant String :=
        Dasyure_FS.Read_Text_File_Under
          (Base,
           Ada.Directories.Compose
             (Ada.Directories.Compose (Base, "grave"), GNAT.MD5.Digest (UID)));
      First : constant Natural := Ada.Strings.Fixed.Index (Text, "" & ASCII.LF);
      Last  : Natural;
   begin
      if First = 0 then
         return "";
      end if;
      Last := Ada.Strings.Fixed.Index (Text (First + 1 .. Text'Last), "" & ASCII.LF);
      return (if Last = 0 then Text (First + 1 .. Text'Last)
              else Text (First + 1 .. Last - 1));
   exception
      when others =>
         return "";
   end Grave_Moved_To;

   --  What a deleted account's address answers ActivityPub: 410 and a
   --  Tombstone, with movedTo when it moved.
   function Actor_Tombstone
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Dasyure_HTTP_Response.Data
   is
      Moved  : constant String := Grave_Moved_To (Config, UID);
      Result : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
   begin
      Dasyure_JSON.Set_Field
        (Result, "@context", "https://www.w3.org/ns/activitystreams");
      Dasyure_JSON.Set_Field
        (Result, "id", To_String (Config.Baseurl) & "/" & UID);
      Dasyure_JSON.Set_Field (Result, "type", String'("Tombstone"));
      Dasyure_JSON.Set_Field (Result, "formerType", String'("Person"));
      if Moved /= "" then
         Dasyure_JSON.Set_Field (Result, "movedTo", Moved);
      end if;
      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S410,
         Dasyure_JSON.Write (Result),
         "application/activity+json");
   end Actor_Tombstone;

   function HTML_Error_Response
     (Status : Dasyure_HTTP_Messages.Status_Code;
      Text   : String) return Dasyure_HTTP_Response.Data
   is
   begin
      return Dasyure_HTTP_Response.Acknowledge
        (Status,
         "<h1>" & Text & " (dasyure)</h1>",
         "text/html; charset=utf-8");
   end HTML_Error_Response;

   function HTML_Not_Found return Dasyure_HTTP_Response.Data is
   begin
      return HTML_Error_Response (Dasyure_HTTP_Messages.S404, "404 Not Found");
   end HTML_Not_Found;

   function Admin_Login_Redirect
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      -- The cookie-scoped throttle is enforced entirely inside
      -- Check_Password (called through Dasyure_Request_Auth just before
      -- this function runs, as part of evaluating Web_UI_Authorized).
      -- Re-checking or re-recording it here would race against the event
      -- Check_Password already recorded for this same attempt, producing
      -- confusing order-dependent responses. This is purely about
      -- presenting a login page and, for a caller with no verified
      -- cookie yet, priming one -- reissuing a cookie when one is
      -- already present would reset its failure count, undoing the
      -- throttle it exists to enforce.
      Cookie : constant String :=
        Dasyure_Rate_Limit.Guard_Cookie_Value (Request);
   begin
      if Cookie = "" then
         return Dasyure_Rate_Limit.Guard_Cookie_Priming_Redirect
           ("/oauth/dasyure-ui-login", Config);
      end if;

      declare
         Result : Dasyure_HTTP_Response.Data :=
           Dasyure_HTTP_Response.Acknowledge
             (Dasyure_HTTP_Messages.S302, "", "text/html; charset=utf-8");
      begin
         Dasyure_HTTP_Response.Set_Location (Result, "/oauth/dasyure-ui-login");
         Dasyure_HTTP_Response.Update_Header
           (Result, "Cache-Control", "no-cache, must-revalidate, max-age=0");
         return Result;
      end;
   end Admin_Login_Redirect;

   function HTML_Bad_Request return Dasyure_HTTP_Response.Data is
   begin
      return HTML_Error_Response (Dasyure_HTTP_Messages.S400, "400 Bad Request");
   end HTML_Bad_Request;

   function Accepted (Content_Type : String) return Dasyure_HTTP_Response.Data is
      Result : Dasyure_HTTP_Response.Data :=
        Dasyure_HTTP_Response.Acknowledge (Dasyure_HTTP_Messages.S202, "", Content_Type);
   begin
      Dasyure_HTTP_Response.Update_Header (Result, "Content-Type", Content_Type);
      return Result;
   end Accepted;

   function Durable_Input_Accepted
     (Status : Dasyure_Queue_Publisher.Verified_Input_Status)
      return Boolean is
     (Status in Dasyure_Queue_Publisher.Input_Published
        | Dasyure_Queue_Publisher.Input_Already_Present);

   --  FEP-c180: a refusal as RFC 9457 Problem Details, with the kind
   --  of problem (about:blank when the FEP has none) and a general title.
   --  Nothing that names an account or a relation between two: the FEP
   --  warns that its extension members can reveal a block.
   function Problem
     (Code  : Dasyure_HTTP_Messages.Status_Code;
      Title : String;
      Kind  : String := "") return Dasyure_HTTP_Response.Data
   is
      Result : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
   begin
      Dasyure_JSON.Set_Field
        (Result, "type",
         (if Kind = "" then "about:blank"
          else "https://w3id.org/fep/c180#" & Kind));
      Dasyure_JSON.Set_Field (Result, "title", Title);
      Dasyure_JSON.Set_Field (Result, "status", Integer (Code));
      return Dasyure_HTTP_Response.Acknowledge
        (Code, Dasyure_JSON.Write (Result), "application/problem+json");
   end Problem;

   --  FEP-268d, for HTML: the pages of an account that did not let its
   --  posts be indexed tell search engines so.
   function No_Index
     (User     : Dasyure_Storage.User;
      Response : Dasyure_HTTP_Response.Data)
      return Dasyure_HTTP_Response.Data
   is
      Result : Dasyure_HTTP_Response.Data := Response;
   begin
      if not User.Indexable then
         Dasyure_HTTP_Response.Update_Header
           (Result, "X-Robots-Tag", "noindex");
      end if;
      return Result;
   end No_Index;

   function Durable_Input_Response
     (Status       : Dasyure_Queue_Publisher.Verified_Input_Status;
      Content_Type : String) return Dasyure_HTTP_Response.Data
   is
      Result : Dasyure_HTTP_Response.Data;
   begin
      case Status is
         when Dasyure_Queue_Publisher.Input_Published
            | Dasyure_Queue_Publisher.Input_Already_Present =>
            return Accepted (Content_Type);
         when Dasyure_Queue_Publisher.Input_Previously_Quarantined
            | Dasyure_Queue_Publisher.Input_Invalid =>
            return Problem
              (Dasyure_HTTP_Messages.S422, "invalid durable input");
         when Dasyure_Queue_Publisher.Input_Too_Large =>
            return Problem (Dasyure_HTTP_Messages.S413, "body too large");
         when Dasyure_Queue_Publisher.Input_Source_Full =>
            Result := Problem
              (Dasyure_HTTP_Messages.S429,
               "source spool capacity exhausted", "rate-limit-exceeded");
            Dasyure_HTTP_Response.Update_Header (Result, "Retry-After", "60");
            return Result;
         when Dasyure_Queue_Publisher.Input_Global_Full
            | Dasyure_Queue_Publisher.Input_IO_Failure
            | Dasyure_Queue_Publisher.Input_Ambiguous_IO
            | Dasyure_Queue_Publisher.Input_Try_Again =>
            --  Overload, owner's decision (doc/spool-memory.md): 429 and
            --  when to come back.
            Result := Problem
              (Dasyure_HTTP_Messages.S429,
               "spool busy, try again later", "rate-limit-exceeded");
            Dasyure_HTTP_Response.Update_Header
              (Result, "Retry-After", "30");
            return Result;
         when Dasyure_Queue_Publisher.Input_Spool_Starting =>
            --  The service is not there yet.
            Result := Problem
              (Dasyure_HTTP_Messages.S503, "spool starting");
            Dasyure_HTTP_Response.Update_Header
              (Result, "Retry-After", "30");
            return Result;
      end case;
   end Durable_Input_Response;

   --  An alias host takes only what is addressed to the alias.
   function Blocked_Forbidden return Dasyure_HTTP_Response.Data is
   begin
      return Problem
        (Dasyure_HTTP_Messages.S403, "blocked", "actor-not-authorized");
   end Blocked_Forbidden;

   function ActivityPub_Not_Found return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404,
         "<h1>404 Not Found (dasyure)</h1>",
         "application/activity+json");
   end ActivityPub_Not_Found;

   function HTML_Gone return Dasyure_HTTP_Response.Data is
   begin
      return HTML_Error_Response (Dasyure_HTTP_Messages.S410, "410 Gone");
   end HTML_Gone;

   function Message_String_Field
     (Message : Dasyure_JSON.Value;
      Name    : String) return String
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Message) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Message, Name)
        and then Dasyure_JSON.Kind (Dasyure_JSON.Get (Message, Name))
          = Dasyure_JSON.String_Value
      then
         return Dasyure_JSON.Get (Message, Name);
      end if;

      return "";
   end Message_String_Field;

   function Object_ID (Value : Dasyure_JSON.Value) return String is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
         return String'(Dasyure_JSON.Get (Value));
      elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
         return Message_String_Field (Value, "id");
      end if;

      return "";
   end Object_ID;

   function Object_Field
     (Message : Dasyure_JSON.Value;
      Name    : String) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Message) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field
        (Message, Name)
      then
         return Dasyure_JSON.Get (Message, Name);
      end if;

      return Dasyure_JSON.Create_Null;
   end Object_Field;

   function Is_Public (Message : Dasyure_JSON.Value) return Boolean
     renames Dasyure_Addressing.Is_Public;

   function Is_Public_To (Message : Dasyure_JSON.Value) return Boolean
     renames Dasyure_Addressing.Is_Public_To;

   function Has_Addressing
     (Message : Dasyure_JSON.Value) return Boolean
   is
      use Dasyure_JSON;

      function Has_Value (Value : Dasyure_JSON.Value) return Boolean is
      begin
         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            return String'(Dasyure_JSON.Get (Value)) /= "";
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
            declare
               Values : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
            begin
               return Length (Values) > 0;
            end;
         end if;
         return False;
      end Has_Value;
   begin
      return Has_Value (Object_Field (Message, "to"))
        or else Has_Value (Object_Field (Message, "cc"));
   end Has_Addressing;

   function Inbound_Audience
     (Message : Dasyure_JSON.Value;
      Object  : Dasyure_JSON.Value) return
        Dasyure_Inbound_Disposition_Helpers.Audience_Class
   is
      Addressed : constant Dasyure_JSON.Value :=
        (if Message_String_Field (Message, "type") in "Create" | "Update"
           and then Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
           and then Has_Addressing (Object)
         then Object
         else Message);
   begin
      if Is_Public_To (Addressed) then
         return Dasyure_Inbound_Disposition_Helpers.Public_Audience;
      elsif Is_Public (Addressed) then
         return Dasyure_Inbound_Disposition_Helpers.Unlisted_Audience;
      end if;
      return Dasyure_Inbound_Disposition_Helpers.Direct_Audience;
   end Inbound_Audience;

   function Read_File (Path : String) return String
     renames Dasyure_FS.Read_Text_File;

   function Cache_Path
     (User      : Dasyure_Storage.User;
      Cache_Dir : String;
      ID        : String) return String
   is
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (User.Basedir), Cache_Dir),
         GNAT.MD5.Digest (ID) & ".json");
   end Cache_Path;

   function Msg_Create_JSON
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value) return String
   is
      Obj_ID : constant String := Message_String_Field (Object, "id");
      Published : constant String :=
        Message_String_Field (Object, "published");
      Atto : constant String :=
        (if Message_String_Field (Object, "attributedTo") /= ""
         then Message_String_Field (Object, "attributedTo")
         else Message_String_Field (Object, "actor"));
      Result : Unbounded_String;
   begin
      Append
        (Result,
         "{""@context"":""https://www.w3.org/ns/activitystreams"","
         & """type"":""Create"","
         & """id"":" & JSON_String (Obj_ID & "/Create") & ","
         & """actor"":" & JSON_String (To_String (User.Actor)));

      if Published /= "" then
         Append (Result, ",""published"":" & JSON_String (Published));
      end if;

      if Atto /= "" then
         Append (Result, ",""attributedTo"":" & JSON_String (Atto));
      end if;

      if Dasyure_JSON.Kind (Object_Field (Object, "cc")) /= Dasyure_JSON.Null_Value then
         Append
           (Result,
            ",""cc"":"
            & String'(Dasyure_JSON.Write (Object_Field (Object, "cc"))));
      end if;

      if Dasyure_JSON.Kind (Object_Field (Object, "to")) /= Dasyure_JSON.Null_Value then
         Append
           (Result,
            ",""to"":"
            & String'(Dasyure_JSON.Write (Object_Field (Object, "to"))));
      else
         Append
           (Result,
            ",""to"":" & JSON_String (Dasyure_Addressing.Public_Address));
      end if;

      Append
        (Result,
         ",""object"":" & String'(Dasyure_JSON.Write (Object)) & "}");

      return To_String (Result);
   end Msg_Create_JSON;

   function Activity_Collection
     (Config : Dasyure_Server_Config.Server_Config;
      User : Dasyure_Storage.User;
      Name : String;
      Dir  : String;
      Max  : Natural;
      Viewer_UID : String := "") return String
   is
      use Dasyure_JSON;
      Index_Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), Dir & ".idx");
      IDs   : String_Vectors.Vector;
      Items : Unbounded_String;
      Count : Natural := 0;
      Collection_ID : constant String := To_String (User.Actor) & "/" & Name;
   begin
      if Name = "outbox" then
         declare
            use type Dasyure_Local_Timeline_Query.Query_Status;
            URIs : Dasyure_JSON.Value;
            Has_More : Boolean;
            Read_Status : Dasyure_Local_Timeline_Query.Query_Status;
         begin
            Dasyure_Local_Timeline_Query.Read_URIs
              (Target => Dasyure_Local_Delivery.User_Target
                 (User, Dasyure_Local_Delivery.Authored_Timeline),
               Max_Items => Dasyure_Local_Timeline_Query.Max_Query_Items,
               URIs => URIs,
               Has_More => Has_More,
               Status => Read_Status);
            if Read_Status = Dasyure_Local_Timeline_Query.Query_Read then
               --  The canonical reader returns newest first; retain the
               --  existing reverse traversal shared with featured items.
               for Index in reverse 1 .. Length (URIs) loop
                  IDs.Append (String'(Dasyure_JSON.Get (Get (URIs, Index))));
               end loop;
            end if;
            Dasyure_Log.Debug_XULF
              (Context => "activitypub.outbox",
               Event => "authored-read",
               Reason => "canonical-authored-query",
               File => "src/activitypub/dasyure_activitypub.adb",
               Line => 1,
               Site => "xulf-85af2f6e-70f6-4d4a-94ba-a39a30b3f582",
               Extra => Dasyure_Log.Field ("actor", To_String (User.Actor))
                 & Dasyure_Log.Field ("action", "read-authored-originals")
                 & Dasyure_Log.Field ("timeline", "authored")
                 & Dasyure_Log.Field
                   ("status", Dasyure_Local_Timeline_Query.Query_Status'Image
                      (Read_Status))
                 & Dasyure_Log.Field ("count", Length (URIs))
                 & Dasyure_Log.Field ("has-more", Boolean'Image (Has_More))
                 & Dasyure_Log.Field
                   ("bound", Dasyure_Local_Timeline_Query.Max_Query_Items)
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "actor,action,timeline,status,count,has-more,bound,retry");
         end;
      elsif Dasyure_FS.Exists (Index_Path) then
         declare
            Data  : constant String := Read_File (Index_Path);
            Start : Natural := Data'First;
         begin
            while Data /= "" and then Start <= Data'Last loop
               declare
                  Stop : constant Natural :=
                    Ada.Strings.Fixed.Index
                      (Source  => Data,
                       Pattern => String'(1 => ASCII.LF),
                       From    => Start);
                  Last : constant Natural :=
                    (if Stop = 0 then Data'Last else Stop - 1);
               begin
                  if Last >= Start then
                     declare
                        Line : constant String := Data (Start .. Last);
                     begin
                        if Line /= "" then
                           IDs.Append (Line);
                        end if;
                     end;
                  end if;

                  exit when Stop = 0;
                  Start := Stop + 1;
               end;
            end loop;
         end;
      end if;

      if not IDs.Is_Empty then
         for Offset in 0 .. Natural (IDs.Length) - 1 loop
            exit when Count >= Max;

            declare
               ID : constant String :=
                 IDs.Element (Positive (Natural (IDs.Length) - Offset));
               Path : constant String := Cache_Path (User, Dir, ID);
               Object : Dasyure_JSON.Value;
               Loaded : Boolean;
            begin
               if Name = "outbox" then
                  Loaded := Dasyure_Storage.Get_Object (Config, ID, Object);
               else
                  Loaded := Dasyure_FS.Exists (Path);
                  if Loaded then
                     Object := Read (Read_File (Path));
                  end if;
               end if;
               if Loaded then
                  if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
                    and then Message_String_Field (Object, "type") = "Note"
                    and then Message_String_Field (Object, "id") /= ""
                    and then Starts_With
                      (Message_String_Field (Object, "id"),
                       To_String (User.Actor) & "/")
                    and then
                      (if Name = "outbox"
                       then Is_Public_To (Object)
                         and then Message_String_Field
                           (Object, "attributedTo") = To_String (User.Actor)
                       else Is_Public (Object))
                  then
                     if Count > 0 then
                        Append (Items, ",");
                     end if;

                     Append
                       (Items,
                        Msg_Create_JSON (User, Object));
                     Count := Count + 1;
                  end if;
               end if;
            exception
               when others =>
                  null;
            end;
         end loop;
      end if;

      declare
         Visible_Total : constant Natural :=
           (if Name = "outbox"
            --  A logged-in viewer gets the real count, which does not use
            --  these two: they are listed only for anyone else.
            then Dasyure_Mental_Health.Visible_Post_Count
              (Viewer_UID      => Viewer_UID,
               Real_Count      => Count,
               Followers_Count =>
                 (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
                  then 0
                  else JSON_File_Count
                    (Ada.Directories.Compose
                       (To_String (User.Basedir), "followers"))),
               Following_Count =>
                 (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
                  then 0
                  else JSON_File_Count
                    (Ada.Directories.Compose
                       (To_String (User.Basedir), "following"))))
            else Count);
      begin
         if Name = "outbox" then
            Dasyure_Log.Debug_XULF
              (Context => "activitypub.outbox",
               Event   => "post-count-rendered",
               Reason  =>
                 (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
                  then "authenticated-real-count"
                  else "anonymous-synthetic-count"),
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 1,
               Site    => "xulf-cb58c2b2-f8ae-42d3-b9b5-bb6b0dd4e076",
               Extra   =>
                 Dasyure_Log.Field ("actor", To_String (User.Actor))
                 & Dasyure_Log.Field
                     ("viewer_uid",
                      (if Viewer_UID = "" then "n/a" else Viewer_UID))
                 & Dasyure_Log.Field
                     ("metric_visibility",
                      (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
                       then "real"
                       else "synthetic"))
                 & Dasyure_Log.Field
                     ("visible_count", Visible_Total'Image),
               Required_Fields =>
                 "actor,viewer_uid,metric_visibility,visible_count");
         end if;

         return "{"
           & """@context"":""https://www.w3.org/ns/activitystreams"","
           & """id"":" & JSON_String (Collection_ID) & ","
           & """type"":""OrderedCollection"","
           & """attributedTo"":" & JSON_String (To_String (User.Actor)) & ","
           & """totalItems"":"
           & Ada.Strings.Fixed.Trim
               (Natural'Image (Visible_Total), Ada.Strings.Both)
           & ",""orderedItems"":[" & To_String (Items) & "]"
           & "}";
      end;
   exception
      when others =>
         return Ordered_Collection (Collection_ID);
   end Activity_Collection;

   function Public_Object_JSON
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String;
      Found  : out Boolean) return String
   is
      Object : Dasyure_JSON.Value;
   begin
      Found := False;

      if not Dasyure_Storage.Get_Object (Config, ID, Object)
        or else not Is_Public (Object)
      then
         return "";
      end if;

      Found := True;
      return Dasyure_JSON.Write (Object);
   end Public_Object_JSON;

   function Replies_Page_JSON
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return String
   is
      use Dasyure_JSON;
      R_ID  : constant String :=
        To_String (User.Actor) & "/r/" &
        ID (ID'First + To_String (User.Actor)'Length + 3 .. ID'Last);
      Items : Dasyure_JSON.Value := Create_Array;
      Children : constant Dasyure_JSON.Value :=
        Dasyure_Storage.Object_Children (Config, ID);
   begin
      if Dasyure_JSON.Kind (Children) = Dasyure_JSON.Array_Value then
         declare
            Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Children);
         begin
            for Index in 1 .. Length (Arr) loop
               declare
                  Child_ID : constant String := Object_ID (Get (Arr, Index));
                  Child    : Dasyure_JSON.Value;
               begin
                  if Child_ID /= ""
                    and then Dasyure_Storage.Get_Object
                      (Config, Child_ID, Child)
                    and then Is_Public (Child)
                  then
                     Append (Items, Create (Child_ID));
                  end if;
               end;
            end loop;
         end;
      end if;

      return "{"
        & """@context"":""https://www.w3.org/ns/activitystreams"","
        & """type"":""CollectionPage"","
        & """id"":" & JSON_String (R_ID & "?page=true") & ","
        & """partOf"":" & JSON_String (R_ID) & ","
        & """items"":" & String'(Write (Items))
        & "}";
   end Replies_Page_JSON;

   function Replies_Summary_JSON
     (Object : Dasyure_JSON.Value;
      Found  : out Boolean) return String
   is
      use Dasyure_JSON;
      Replies : Dasyure_JSON.Value := Object_Field (Object, "replies");
   begin
      Found := False;

      if Dasyure_JSON.Kind (Replies) /= Dasyure_JSON.Object_Value then
         return "";
      end if;

      Replies := Dasyure_JSON.With_Field (Replies, "@context", Dasyure_JSON.Create
        ("https://www.w3.org/ns/activitystreams"));
      Found := True;
      return Write (Replies);
   end Replies_Summary_JSON;

   --  True when the activity was produced by one of our own users.
   function Own_Activity
     (Config  : Dasyure_Server_Config.Server_Config;
      Message : Dasyure_JSON.Value) return Boolean
   is
      Actor : constant String := Message_String_Field (Message, "actor");
      Base  : constant String := To_String (Config.Baseurl) & "/";
   begin
      return Actor'Length > Base'Length
        and then Actor (Actor'First .. Actor'First + Base'Length - 1) = Base;
   end Own_Activity;

   function Digest_Header_Matches
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String) return Boolean
   is
      Header : constant String :=
        Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "digest");
      Hash : constant GNAT.SHA256.Binary_Message_Digest :=
        GNAT.SHA256.Digest (Payload);
      Expected : constant String :=
        "SHA-256=" & Dasyure_Base64.Encode (Hash);
   begin
      -- A request with no Digest header at all is still accepted here and
      -- deferred to the real authentication boundary (Check_Signature at
      -- queue-processing time, which now requires "digest" among the
      -- cryptographically-signed headers -- see Headers_Include_Required).
      -- What this check exists to catch is a Digest header that IS present
      -- but does not match the body actually delivered: e.g. a captured,
      -- validly-signed envelope replayed with a substituted body keeps the
      -- old Digest/Signature header values, which no longer match the new
      -- body's real hash.
      return Header = "" or else Header = Expected;
   end Digest_Header_Matches;

   function HTML_Tag_Links_Target (Payload, Target : String) return Boolean is
      Lower : constant String := Ada.Strings.Fixed.Translate
        (Payload, Ada.Strings.Maps.Constants.Lower_Case_Map);
      Pos   : Natural := Lower'First;
   begin
      while Pos <= Lower'Last loop
         declare
            A_Pos : constant Natural :=
              Ada.Strings.Fixed.Index
                (Lower (Pos .. Lower'Last), "<a ");
            Link_Pos : constant Natural :=
              Ada.Strings.Fixed.Index
                (Lower (Pos .. Lower'Last), "<link ");
            Open_Pos : Natural := 0;
         begin
            if A_Pos = 0 then
               Open_Pos := Link_Pos;
            elsif Link_Pos = 0 or else A_Pos < Link_Pos then
               Open_Pos := A_Pos;
            else
               Open_Pos := Link_Pos;
            end if;

            exit when Open_Pos = 0;

            declare
               Close_Pos : constant Natural :=
                 Ada.Strings.Fixed.Index
                   (Payload (Open_Pos .. Payload'Last), ">");
            begin
               exit when Close_Pos = 0;

               if Contains (Payload (Open_Pos .. Close_Pos), Target) then
                  return True;
               end if;

               Pos := Close_Pos + 1;
            end;
         end;
      end loop;

      return False;
   end HTML_Tag_Links_Target;

   function Webmention_Hook (Source, Target : String) return Integer is
      Result : constant Dasyure_S2S_HTTP.HTTP_Result :=
        Dasyure_S2S_HTTP.Plain_Get_HTML
          (Source, Dasyure_Version.Runtime_Product_Token, 6.0);
      Payload : constant String := To_String (Result.Payload);
   begin
      if Result.Status < 200 or else Result.Status > 299 then
         return -1;
      end if;

      if Payload = "" then
         return -2;
      end if;

      if HTML_Tag_Links_Target (Payload, Target) then
         return 1;
      end if;

      return 0;
   end Webmention_Hook;

   function Webmention_Target_UID
     (Config : Dasyure_Server_Config.Server_Config;
      Target : String) return String
   is
      Baseurl : constant String := To_String (Config.Baseurl);
      Suffix  : constant String :=
        Target (Target'First + Baseurl'Length .. Target'Last);
      Slash   : Natural;
   begin
      if Suffix'Length < 2 or else Suffix (Suffix'First) /= '/' then
         return "";
      end if;

      Slash := Ada.Strings.Fixed.Index
        (Suffix (Suffix'First + 1 .. Suffix'Last), "/");

      if Slash = 0 then
         return Suffix (Suffix'First + 1 .. Suffix'Last);
      end if;

      return Suffix (Suffix'First + 1 .. Slash - 1);
   end Webmention_Target_UID;

   function Handle_Webmention_Hook
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Params : constant Dasyure_HTTP_Parameters.List := Dasyure_HTTP_Request.Parameters (Request);
      Source : constant String :=
        (if Dasyure_HTTP_Parameters.Exist (Params, "source")
         then Dasyure_HTTP_Parameters.Get (Params, "source")
         else "");
      Target : constant String :=
        (if Dasyure_HTTP_Parameters.Exist (Params, "target")
         then Dasyure_HTTP_Parameters.Get (Params, "target")
         else "");
      Baseurl : constant String := To_String (Config.Baseurl);
      User    : Dasyure_Storage.User;
   begin
      if Source = "" or else Target = "" then
         Dasyure_Log.Info_XULF
           (Context => "webmention.hook",
            Event   => "rejected",
            Reason  => "bad-source-or-target",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 760,
            Site    => "xulf-701f52f8-a354-4b76-8c5c-7e47547170ea",
            Extra   =>
              Dasyure_Log.Field
                ("source-present", Boolean'Image (Source /= ""))
              & Dasyure_Log.Field
                ("target-present", Boolean'Image (Target /= ""))
              & Dasyure_Log.Field ("source-bytes", Source'Length)
              & Dasyure_Log.Field ("target-bytes", Target'Length),
            Required_Fields =>
              "source-present,target-present,source-bytes,target-bytes");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
      end if;

      if not Starts_With (Target, Baseurl) then
         Dasyure_Log.Info_XULF
           (Context => "webmention.hook",
            Event   => "rejected",
            Reason  => "unknown-target",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 780,
            Site    => "xulf-32ea3be9-7a1a-4378-8a17-bb3cbabbf2f5",
            Extra   =>
              Dasyure_Log.Field ("source", Source)
              & Dasyure_Log.Field ("target", Target)
              & Dasyure_Log.Field ("baseurl", Baseurl),
            Required_Fields => "source,target,baseurl");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
      end if;

      declare
         UID : constant String := Webmention_Target_UID (Config, Target);
      begin
         if UID = ""
           or else not Dasyure_Storage.Open_User (Config, UID, User)
         then
            Dasyure_Log.Info_XULF
              (Context => "webmention.hook",
               Event   => "rejected",
               Reason  => "target-user-not-found",
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 811,
               Site    => "xulf-1707d0ad-d38c-5762-80bc-37cc9c91f5f5",
               Extra   =>
                 Dasyure_Log.Field ("source", Source)
                 & Dasyure_Log.Field ("target", Target)
                 & Dasyure_Log.Field ("uid", UID)
                 & Dasyure_Log.Field ("response", 400)
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields => "source,target,uid,response,retry");
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
         end if;
      end;

      declare
         Result : constant Integer := Webmention_Hook (Source, Target);
      begin
         if Result > 0 then
            if not Dasyure_Queue.Notify_Webmention
              (Config, User, Source, Target)
            then
               Dasyure_Log.Error_XULF
                 (Context => "webmention.hook",
                  Event   => "notification-failed",
                  Reason  => "notify-add-failed",
                  File    => "src/activitypub/dasyure_activitypub.adb",
                  Line    => 832,
                  Extra   =>
                    Dasyure_Log.Field ("source", Source)
                    & Dasyure_Log.Field ("target", Target)
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("retry", "true"));
            end if;
         end if;

         Dasyure_Log.Info_XULF
           (Context => "webmention.hook",
            Event   => "processed",
            Reason  => "webmention-hook-result",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 837,
            Extra   =>
              Dasyure_Log.Field ("source", Source)
              & Dasyure_Log.Field ("target", Target)
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("result", Result));
      end;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S200, "" & ASCII.LF, "text/plain");
   end Handle_Webmention_Hook;

   --  What a GET to authorize_interaction answers with: the action, the
   --  thing it would act on, and a button.  The form posts to the same
   --  address, and the script attached to it adds the UI header, so a
   --  page on another site cannot reproduce the request even if it
   --  copies the form.
   function Interaction_Confirmation_Page
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Params : constant Dasyure_HTTP_Parameters.List :=
        Dasyure_HTTP_Request.Parameters (Request);
      On_Success : constant String :=
        Dasyure_HTTP_Parameters.Get (Params, "on-success");
      On_Cancel : constant String :=
        Dasyure_HTTP_Parameters.Get (Params, "on-cancel");
      --  Cancel leaves as the site that sent the visitor asked, through
      --  the page that shows where; with no such site, back to Home.
      Cancel_Target : constant String :=
        (if On_Cancel = "" then To_String (User.Actor) & "/admin"
         else To_String (Config.Baseurl) & "/leave?to="
              & Dasyure_Escaping_Helpers.URL_Query_Encode (On_Cancel));
      Action_Param : constant String :=
        Dasyure_HTTP_Parameters.Get (Params, "action");
      ID_Param : constant String :=
        Dasyure_HTTP_Parameters.Get (Params, "id");
      Kind : constant Dasyure_ActivityPub_Helpers.Interaction_Action :=
        Dasyure_ActivityPub_Helpers.Parse_Interaction_Action (Action_Param);
      Well_Formed : constant Boolean :=
        Kind /= Dasyure_ActivityPub_Helpers.Interaction_Invalid
        and then ID_Param /= ""
        and then Dasyure_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
          (ID_Param);
      Verb : constant String :=
        (case Kind is
           when Dasyure_ActivityPub_Helpers.Interaction_Follow => "follow",
           when Dasyure_ActivityPub_Helpers.Interaction_Like => "like",
           when Dasyure_ActivityPub_Helpers.Interaction_Boost => "boost",
           when Dasyure_ActivityPub_Helpers.Interaction_Dislike => "dislike",
           when Dasyure_ActivityPub_Helpers.Interaction_Invalid => "");
   begin
      if not Well_Formed then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF,
            "text/plain");
      end if;

      return Dasyure_HTTP_Response.Build
        ("text/html; charset=utf-8",
         "<!DOCTYPE html>" & ASCII.LF
         & "<html lang=""en""><head><meta charset=""utf-8"">"
         & "<meta name=""viewport"" content=""width=device-width,"
         & " initial-scale=1"">"
         & "<title>Confirm</title>" & Dasyure_UI.PWA_Head
         & "</head><body>"
         & "<h1>Confirm this action</h1>"
         & "<p>You are about to <strong>"
         & Dasyure_Escaping_Helpers.HTML_Encode (Verb)
         & "</strong> as <strong>"
         & Dasyure_Escaping_Helpers.HTML_Encode (To_String (User.UID))
         & "</strong>:</p><p><code>"
         & Dasyure_Escaping_Helpers.HTML_Encode (ID_Param)
         & "</code></p>"
         & "<form method=""post"" id=""confirm"">"
         & "<input type=""hidden"" name=""action"" value="""
         & Dasyure_Escaping_Helpers.HTML_Encode (Action_Param) & """>"
         & "<input type=""hidden"" name=""id"" value="""
         & Dasyure_Escaping_Helpers.HTML_Encode (ID_Param) & """>"
         & "<input type=""hidden"" name=""on-success"" value="""
         & Dasyure_Escaping_Helpers.HTML_Encode (On_Success) & """>"
         & "<button type=""submit"">Yes, "
         & Dasyure_Escaping_Helpers.HTML_Encode (Verb)
         & "</button> <a href="""
         & Dasyure_Escaping_Helpers.HTML_Encode (Cancel_Target)
         & """>Cancel</a></form>"
         & "<script>document.getElementById('confirm')"
         & ".addEventListener('submit',function(e){e.preventDefault();"
         & "var f=e.target;fetch(location.pathname,{method:'POST',"
         & "headers:{'X-Instance-UI':'1',"
         & "'Content-Type':'application/x-www-form-urlencoded'},"
         & "credentials:'same-origin',"
         & "body:new URLSearchParams(new FormData(f))})"
         & ".then(function(r){location.href=r.redirected?r.url:'/';});});"
         & "</script>"
         & "</body></html>");
   end Interaction_Confirmation_Page;

   function Answer_Get
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Accept_Header : constant String :=
        Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "accept");
      UID  : Unbounded_String;
      Rest : Unbounded_String;
      User : Dasyure_Storage.User;
      Path : constant String := Dasyure_HTTP_Request.URI (Request);
      Viewer_UID : constant String :=
        Dasyure_Request_Auth.Existing_Credential_UID (Request, Config);

      package Fetch renames Dasyure_Inbound_Signature_Helpers;

      --  Authorized fetch: who signed the GET and whether the account's
      --  rules let them read it.  The signer is the key's actor: the
      --  key id without its fragment, or without a trailing /main-key.
      function Fetch_Verdict (Is_Actor : Boolean) return Fetch.Fetch_Verdict is
         use type Dasyure_Remote_Policy.Message_Count;
         Secure : constant Boolean :=
           Dasyure_Server_Config.Authorized_Fetch (Config);
         Local  : constant Boolean :=
           Dasyure_Mental_Health.Is_Authenticated (Viewer_UID);
         Fields : constant Dasyure_HTTP_Fields.List :=
           Dasyure_HTTP_Request.Header (Request);
         Key_ID : Dasyure_Storage.Text;
         Error  : Dasyure_Storage.Text;
         Result : Fetch.Signature_Verification_Result := Fetch.Signature_Invalid;

         function Owner (Key : String) return String is
            Hash : constant Natural := Ada.Strings.Fixed.Index (Key, "#");
            Tail : constant String := "/main-key";
         begin
            if Hash > Key'First then
               return Key (Key'First .. Hash - 1);
            elsif Key'Length > Tail'Length
              and then Key (Key'Last - Tail'Length + 1 .. Key'Last) = Tail
            then
               return Key (Key'First .. Key'Last - Tail'Length);
            end if;
            return Key;
         end Owner;
      begin
         if Secure and then not Local
           and then (Dasyure_HTTP_Fields.Get_Values (Fields, "signature") /= ""
                     or else Dasyure_HTTP_Fields.Get_Values
                       (Fields, "signature-input") /= "")
         then
            Result := Dasyure_S2S_HTTP.Verify_Signature
              (Config,
               Dasyure_HTTP_In_Boundary.ActivityPub_Request_Snapshot
                 (Request, ""),
               Key_ID, Error);
         end if;
         return Fetch.Authorized_Fetch_Verdict
           (Secure_Mode    => Secure,
            Local_Reader   => Local,
            Is_Actor       => Is_Actor,
            Signature      => Result,
            Signer_Blocked =>
              Result = Fetch.Signature_Verified
              and then Dasyure_Remote_Policy_Gate.Outbound_Rule
                (Config, To_String (UID), Owner (To_String (Key_ID))).Maximum = 0);
      end Fetch_Verdict;

      function Refused (Verdict : Fetch.Fetch_Verdict)
        return Dasyure_HTTP_Response.Data is
        (case Verdict is
            when Fetch.Refuse_Signer =>
              Problem (Dasyure_HTTP_Messages.S403, "signer not allowed",
                       "principal-not-authorized"),
            when Fetch.Try_Later =>
              Problem (Dasyure_HTTP_Messages.S503,
                       "signature verification temporarily unavailable"),
            when others =>
              Problem (Dasyure_HTTP_Messages.S401, "signature required",
                       "principal-not-authorized"));

   begin
      if not Split_User_Path (Path, To_String (Config.Prefix), UID, Rest) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
      end if;

      if not Dasyure_Storage.Open_User (Config, To_String (UID), User) then
         if Grave_Exists (Config, To_String (UID)) then
            if To_String (Rest) = ""
              and then Dasyure_HTTP_In_Helpers.Is_Activity_JSON_Accept_Header
                (Accept_Header)
            then
               return Actor_Tombstone (Config, To_String (UID));
            end if;
            return HTML_Gone;
         else
            return HTML_Not_Found;
         end if;
      end if;

      if To_String (Rest) = "logout" then
         --  A link on someone else's page used to be able to sign this
         --  user out.  Harmless next to the interaction routes, and
         --  fixed the same way it is there: the browser says where the
         --  request came from, and we listen.
         if Dasyure_Request_Auth.Cross_Site_Request (Request) then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S403, "cross-site" & ASCII.LF,
               "text/plain");
         end if;

         declare
            Target : constant String := "/" & To_String (UID);
            Result : Dasyure_HTTP_Response.Data :=
              Dasyure_HTTP_Response.Acknowledge
                (Dasyure_HTTP_Messages.S303, Target, "text/html; charset=utf-8");
         begin
            Dasyure_HTTP_Response.Set_Location (Result, Target);
            Dasyure_HTTP_Response.Update_Header
              (Result, "Cache-Control", "no-store");
            Dasyure_HTTP_Response.Add_Header
              (Result, "Clear-Site-Data", """cache""");
            --  Only the user's own session ends the federated view's
            --  work for them; anybody can open this address.
            if Dasyure_Auth.UI_Session_UID
                 (Request, Config, Require_UI_Header => False)
              = To_String (UID)
            then
               Dasyure_Federated_View.Forget (To_String (UID));
            end if;
            Dasyure_Auth.Clear_UI_Session (Request, Result, Config);
            return Result;
         end;
      end if;

      if To_String (Rest) = "authorize_interaction" then
         --  A GET never acts.  The session cookie is SameSite=Lax, which
         --  the browser does send on a top-level navigation from another
         --  site, so a link on a page elsewhere used to be enough to
         --  make this account follow, like or boost whatever the link
         --  named, and the result went out to the Fediverse.  All a GET
         --  does now is show what is about to happen and ask.
         if not Dasyure_Request_Auth.Web_UI_Authorized
           (Request, User, Config)
         then
            return Dasyure_Auth.Unauthorized (User, Config);
         end if;

         return Interaction_Confirmation_Page (Request, User, Config);
      end if;


      --  Everything under admin/ is for signed-in people, and that is a
      --  rule rather than a list.  It used to be twenty-two paths
      --  spelled out here: a path missing from them was not refused,
      --  it fell past and was served to anybody.  Adding a page meant
      --  remembering to add it in two places, and forgetting once was
      --  a settings page without a login.
      --
      --  Dispatch below may stay a list, because a name missing from
      --  it is a 404.  A gate that fails open and a router that fails
      --  closed are not the same kind of list.
      if To_String (Rest) = "admin"
        or else Starts_With (To_String (Rest), "admin/")
      then
         if not Dasyure_Request_Auth.Web_UI_Authorized
           (Request, User, Config)
         then
            return Admin_Login_Redirect (Request, Config);
         end if;

         --  One gear, one sidebar, one window per subject.  The slug
         --  is resolved against the panel table rather than matched
         --  here, so a page exists because there is a row and for no
         --  other reason.
         if Starts_With
           (To_String (Rest),
            "admin/settings/"
            & Dasyure_UI_Panels.Layout
                (Dasyure_UI_Panels.Account_Lists).Slug.all & "/")
         then
            declare
               Full  : constant String := To_String (Rest);
               First : constant Positive :=
                 Full'First + 16
                 + Dasyure_UI_Panels.Layout
                     (Dasyure_UI_Panels.Account_Lists).Slug.all'Length;
            begin
               return Dasyure_UI.Export_Account_List
                 (User, Config, Full (First .. Full'Last));
            end;
         elsif Starts_With (To_String (Rest), "admin/settings") then
            declare
               Full : constant String := To_String (Rest);
               Slug : constant String :=
                 (if Full = "admin/settings" or else Full = "admin/settings/"
                  then Dasyure_UI_Panels.Layout
                         (Dasyure_UI_Panels.Profile).Slug.all
                  else Full (Full'First + 15 .. Full'Last));
               Found : Boolean;
               Which : Dasyure_UI_Panels.Panel;
               Is_Admin : constant Boolean :=
                 Dasyure_Instance_Health_Helpers.Is_Instance_Admin
                   (To_String (User.UID), To_String (Config.Admin_Account));
            begin
               Dasyure_UI_Panels.Resolve (Slug, Found, Which);
               if not Found
                 or else not Dasyure_UI_Panels.Visible_To (Which, Is_Admin)
               then
                  --  Refused rather than hidden.  Leaving the item out
                  --  of the menu is decoration; this is the door.
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF,
                     "text/plain");
               end if;
               case Which is
                  when Dasyure_UI_Panels.Form_Panel =>
                     return Dasyure_UI.Settings_Page (User, Config, Which);
                  when Dasyure_UI_Panels.Instance =>
                     return Dasyure_UI.Instance_Profile_Page (User, Config);
                  when Dasyure_UI_Panels.Remote_Users =>
                     return Dasyure_UI.Policy_Page
                       (User, Config, Instance => False,
                        Prefill => Dasyure_HTTP_Request.Parameter
                          (Request, "account"));
                  when Dasyure_UI_Panels.Remote_Instances =>
                     return Dasyure_UI.Policy_Page
                       (User, Config, Instance => True,
                        Prefill => Dasyure_HTTP_Request.Parameter
                          (Request, "host"));
                  when Dasyure_UI_Panels.Flags =>
                     return Dasyure_UI.Flags_Page (User, Config);
                  when Dasyure_UI_Panels.Account_Lists =>
                     return Dasyure_UI.Account_Lists_Page (User, Config);
                  when Dasyure_UI_Panels.Groups =>
                     return Dasyure_UI.Groups_Page (User, Config);
                  when Dasyure_UI_Panels.Users =>
                     return Dasyure_UI.Users_Page (User, Config);
                  when Dasyure_UI_Panels.Feeds =>
                     return Dasyure_UI.Feeds_Page (User, Config);
                  when Dasyure_UI_Panels.Stats =>
                     return Dasyure_UI.Stats_Page (User, Config);
                  when Dasyure_UI_Panels.Client_Panel =>
                     --  Drawn by the browser: the slug is the view it
                     --  asks for, so these two need no arm each.
                     return Dasyure_UI.Admin_Page
                       (User, Config,
                        View => Dasyure_UI_Panels.Layout (Which).Slug.all,
                        In_Settings => True);
               end case;
            end;
         elsif To_String (Rest) = "admin/user-setup"
           or else To_String (Rest) = "admin/user-setup/advanced"
         then
            --  The addresses the settings page used to answer at.  They
            --  still work, and they land on the first panel: one form
            --  became ten pages, and there is no single page left for
            --  an old link to mean.
            return Dasyure_UI.Settings_Page (User, Config);
         elsif To_String (Rest) = "admin/instance-setup" then
            return Dasyure_UI.Instance_Profile_Page (User, Config);
         elsif To_String (Rest) = "admin/user-setup/advanced/resettle/key" then
            return Dasyure_UI.Export_Resettling_Key (User, Config);
         elsif To_String (Rest) = "admin/notifications" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "notifications");
         elsif To_String (Rest) = "admin/federated" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "federated");
         elsif To_String (Rest) = "admin/groups" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "groups");
         elsif To_String (Rest) = "admin/people" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "people");
         elsif To_String (Rest) = "admin/follow-requests" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "follow-requests");
         elsif To_String (Rest) = "admin/bookmarks" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "bookmarks");
         elsif To_String (Rest) = "admin/admirations" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "admirations");
         elsif To_String (Rest) = "admin/gallery" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "gallery");
         elsif To_String (Rest) = "admin/drafts" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "drafts");
         elsif To_String (Rest) = "admin/scheduled" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "scheduled");
         elsif To_String (Rest) = "admin/pinned" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "pinned");
         elsif To_String (Rest) = "admin/discussions" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "discussions");
         elsif To_String (Rest) = "admin/followed-tags" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "followed-tags");
         elsif To_String (Rest) = "admin/lists" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "lists");
         elsif To_String (Rest) = "admin/search" then
            return Dasyure_UI.Admin_Page
              (User, Config, View => "search");
         elsif Starts_With (To_String (Rest), "admin/status/") then
            declare
               P : constant String := To_String (Rest);
               Resource : constant String :=
                 P (P'First + 13 .. P'Last);
            begin
               if Is_UI_Resource (Resource) then
                  return Dasyure_UI.Admin_Page
                    (User, Config, View => "status", Resource => Resource);
               end if;
            end;
         elsif Starts_With (To_String (Rest), "admin/account/") then
            declare
               P : constant String := To_String (Rest);
               Resource : constant String :=
                 P (P'First + 14 .. P'Last);
            begin
               if Is_UI_Resource (Resource) then
                  return Dasyure_UI.Admin_Page
                    (User, Config, View => "account", Resource => Resource);
               end if;
            end;
         elsif Starts_With (To_String (Rest), "admin/list/") then
            declare
               P : constant String := To_String (Rest);
               Resource : constant String :=
                 P (P'First + 11 .. P'Last);
            begin
               if Is_UI_Resource (Resource) then
                  return Dasyure_UI.Admin_Page
                    (User, Config, View => "list", Resource => Resource);
               end if;
            end;
         elsif Starts_With (To_String (Rest), "admin/tag/") then
            declare
               P : constant String := To_String (Rest);
               Resource : constant String :=
                 P (P'First + 10 .. P'Last);
            begin
               if Is_Hashtag (Resource) then
                  return Dasyure_UI.Admin_Page
                    (User, Config, View => "tag", Resource => Resource);
               end if;
            end;
         else
            return Dasyure_UI.Admin_Page (User, Config);
         end if;

         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
      end if;

      if Starts_With (To_String (Rest), "s/")
        and then To_String (Rest)'Length > 2
      then
         declare
            P : constant String := To_String (Rest);
            Name : constant String := P (P'First + 2 .. P'Last);
         begin
            return Static_Media_Response (User, Name, Path);
         end;
      end if;

      if Accept_Header /= ""
        and then not Dasyure_HTTP_In_Helpers.Is_Activity_JSON_Accept_Header
          (Accept_Header)
        and then Dasyure_HTTP_In_Helpers.Has_Activity_JSON_Accept_Fragment
          (Accept_Header)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S406,
            "unsupported ActivityPub Accept header" & ASCII.LF,
            "text/plain");
      end if;

      --  The blog is gone, on purpose: its addresses say so.
      if To_String (Rest) = "blog"
        or else Starts_With (To_String (Rest), "blog/")
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S410, "gone" & ASCII.LF, "text/plain");
      end if;

      if Rest = Null_Unbounded_String then
         if Accept_Header /= ""
           and then Dasyure_HTTP_In_Helpers.Is_Activity_JSON_Accept_Header
             (Accept_Header)
         then
            declare
               Verdict : constant Fetch.Fetch_Verdict := Fetch_Verdict (True);
            begin
               case Verdict is
                  when Fetch.Serve_Whole =>
                     return Dasyure_Actor.Handle (Request, Config);
                  when Fetch.Serve_Key_Only =>
                     return Dasyure_HTTP_Response.Build
                       ("application/activity+json",
                        Dasyure_Actor.Key_Only_JSON (User, Config));
                  when others =>
                     return Refused (Verdict);
               end case;
            end;
         else
            return No_Index
              (User, Dasyure_UI.Public_Page (User, Config, Viewer_UID));
         end if;
      end if;

      --  A post's own address, asked for by a browser.  Every note this
      --  instance publishes names this address as the one a reader
      --  should open, and everything below here is ActivityPub only --
      --  so until now each post advertised a link that answered 404 to
      --  anybody following it, on this instance or any other.
      if Starts_With (To_String (Rest), "p/")
        and then
          (Accept_Header = ""
           or else not Dasyure_HTTP_In_Helpers.Is_Activity_JSON_Accept_Header
             (Accept_Header))
      then
         return No_Index
           (User,
            Dasyure_UI.Public_Status_Page
              (User, Config,
               To_String (User.Actor) & "/" & To_String (Rest), Viewer_UID));
      end if;

      if Accept_Header = ""
        or else not Dasyure_HTTP_In_Helpers.Is_Activity_JSON_Accept_Header
          (Accept_Header)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
      end if;

      declare
         Verdict : constant Fetch.Fetch_Verdict := Fetch_Verdict (False);
      begin
         if Verdict not in Fetch.Serve_Whole then
            return Refused (Verdict);
         end if;
      end;

      declare
         P     : constant String := To_String (Rest);
         Actor : constant String := To_String (User.Actor);
         Total : Natural := 0;
      begin
         if P = "outbox" then
            return Dasyure_HTTP_Response.Build
              ("application/activity+json",
               Activity_Collection
                 (Config, User, "outbox", "public", Config.Max_Public_Entries,
                  Viewer_UID));
         elsif P = "featured" then
            return Dasyure_HTTP_Response.Build
              ("application/activity+json",
               Activity_Collection
                 (Config, User, "featured", "pinned", Natural'Last));
         elsif P = "followers_synchronization" then
            --  FEP-8fcf: only for a signed request, and only the
            --  followers on the signer's own server.
            declare
               Snapshot : constant Dasyure_JSON.Value :=
                 Dasyure_HTTP_In_Boundary.ActivityPub_Request_Snapshot
                   (Request, "");
               Signer : Dasyure_Storage.Text;
               Error  : Dasyure_Storage.Text;
            begin
               if Dasyure_S2S_HTTP.Verify_Signature
                   (Config, Snapshot, Signer, Error,
                    Fetch_UID => To_String (UID))
                 /= Dasyure_S2S_HTTP.Signature_Verified
               then
                  return Problem
                    (Dasyure_HTTP_Messages.S401, "signature required",
                     "principal-not-authorized");
               end if;
               return Dasyure_HTTP_Response.Build
                 ("application/activity+json",
                  Dasyure_Followers_Sync.Partial_Collection
                    (Config, User, To_String (Signer)));
            end;
         elsif P = "followers" or else P = "following" then
            if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
            then
               Total := JSON_File_Count
                 (Ada.Directories.Compose (To_String (User.Basedir), P));
            else
               Total := Dasyure_Mental_Health.Visible_Contact_Count
                 (Viewer_UID => Viewer_UID,
                  Real_Count => 0);
            end if;

            Dasyure_Log.Debug_XULF
              (Context => "activitypub.contact-collection",
               Event   => "rendered",
               Reason  =>
                 (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
                  then "authenticated-real-count-identities-hidden"
                  else "anonymous-synthetic-count-identities-hidden"),
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 1,
               Site    => "xulf-0f785ada-b907-446d-98bc-4d3038a6cc49",
               Extra   =>
                 Dasyure_Log.Field ("actor", Actor)
                 & Dasyure_Log.Field ("collection", P)
                 & Dasyure_Log.Field
                     ("viewer_uid",
                      (if Viewer_UID = "" then "n/a" else Viewer_UID))
                 & Dasyure_Log.Field
                     ("metric_visibility",
                      (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
                       then "real"
                       else "synthetic"))
                 & Dasyure_Log.Field ("identity_visibility", "hidden")
                 & Dasyure_Log.Field ("visible_count", Total'Image),
               Required_Fields =>
                 "actor,collection,viewer_uid,metric_visibility,"
                 & "identity_visibility,visible_count");

            return Dasyure_HTTP_Response.Build
              ("application/activity+json",
               Ordered_Collection (Actor & "/" & P, Total));
         elsif Starts_With (P, "s/") and then P'Length > 2 then
            declare
               Name : constant String := P (P'First + 2 .. P'Last);
            begin
               return Static_Media_Response (User, Name, Path);
            end;
         elsif Starts_With (P, "p/") then
            declare
               Found : Boolean;
               Payload_JSON : constant String :=
                 Public_Object_JSON (Config, User, Actor & "/" & P, Found);
            begin
               if Found then
                  return Dasyure_HTTP_Response.Build
                    ("application/activity+json", Payload_JSON);
               end if;
            end;
         elsif Starts_With (P, "c/") and then P'Length > 2 then
            --  A thread begun here (FEP-f228).
            declare
               Params  : constant Dasyure_HTTP_Parameters.List :=
                 Dasyure_HTTP_Request.Parameters (Request);
               Page_Text : constant String :=
                 (if Dasyure_HTTP_Parameters.Exist (Params, "page")
                  then Dasyure_HTTP_Parameters.Get (Params, "page")
                  else "0");
               Page    : Natural := 0;
            begin
               if Page_Text'Length in 1 .. 6
                 and then (for all C of Page_Text => C in '0' .. '9')
               then
                  Page := Natural'Value (Page_Text);
                  declare
                     Payload_JSON : constant String :=
                       Dasyure_Thread_Backfill.Collection_JSON
                         (Config, Actor, Actor & "/p/" & P (P'First + 2 .. P'Last),
                          Page);
                  begin
                     if Payload_JSON /= "" then
                        return Dasyure_HTTP_Response.Build
                          ("application/activity+json", Payload_JSON);
                     end if;
                  end;
               end if;
            end;
         elsif Starts_With (P, "q/") and then P'Length > 2 then
            --  Our consent to a quote (FEP-044f), for as long as it holds
            --  and the quoted post is there for everybody.
            declare
               use type Dasyure_Quote_Helpers.Quote_State;
               Item   : Dasyure_Quotes.Quote_Record;
               Object : Dasyure_JSON.Value;
            begin
               if Dasyure_Quotes.Find_By_Stamp (Config, Actor & "/" & P, Item)
                 and then Item.State = Dasyure_Quote_Helpers.Accepted
                 and then Dasyure_Storage.Get_Object
                   (Config, To_String (Item.Target), Object)
                 and then Is_Public (Object)
               then
                  return Dasyure_HTTP_Response.Build
                    ("application/activity+json",
                     Dasyure_JSON.Write (Dasyure_Quotes.Stamp_JSON (Item)));
               end if;
            end;
         elsif Starts_With (P, "r/") and then P'Length > 2 then
            declare
               Params : constant Dasyure_HTTP_Parameters.List :=
                 Dasyure_HTTP_Request.Parameters (Request);
               Post_Path : constant String := "p/" & P (P'First + 2 .. P'Last);
               Post_ID   : constant String := Actor & "/" & Post_Path;
               Object    : Dasyure_JSON.Value;
               Found     : Boolean;
            begin
               if Dasyure_Storage.Get_Object (Config, Post_ID, Object)
                 and then Is_Public (Object)
               then
                  if Dasyure_HTTP_Parameters.Exist (Params, "page") then
                     return Dasyure_HTTP_Response.Build
                       ("application/activity+json",
                        Replies_Page_JSON (Config, User, Post_ID));
                  else
                     declare
                        Payload_JSON : constant String :=
                          Replies_Summary_JSON (Object, Found);
                     begin
                        if Found then
                           return Dasyure_HTTP_Response.Build
                             ("application/activity+json", Payload_JSON);
                        end if;
                     end;
                  end if;
               end if;
            end;
         end if;
      end;

      return ActivityPub_Not_Found;
   end Answer_Get;

   function Handle_Get
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Result : Dasyure_HTTP_Response.Data := Answer_Get (Request, Config);
   begin
      --  Under authorized fetch the same address answers differently to
      --  a signed and an unsigned GET: a cache must not mix them.
      if Dasyure_Server_Config.Authorized_Fetch (Config) then
         declare
            Old : constant String :=
              Dasyure_HTTP_Response.Header (Result, "Vary");
         begin
            if Old = "" then
               Dasyure_HTTP_Response.Add_Header (Result, "Vary", "Signature");
            else
               Dasyure_HTTP_Response.Update_Header
                 (Result, "Vary", Old & ", Signature");
            end if;
         end;
      end if;
      return Result;
   end Handle_Get;

   --  Where the answer to one delivery spent its time.
   type Inbox_Times is record
      Signature_Start : Ada.Calendar.Time := Ada.Calendar.Clock;
      Spool_Start     : Ada.Calendar.Time := Ada.Calendar.Clock;
      Signature       : Duration := 0.0;
      Spool           : Duration := 0.0;
      --  Whose signature it was, and why it was not taken: who keeps a
      --  sender waiting is the question a slow answer asks.
      Key_ID          : Unbounded_String;
      Key_Error       : Unbounded_String;
   end record;

   --  keyId="..." out of a Signature header; "" without one (an RFC
   --  9421 signature names it in Signature-Input).
   function Key_Of (Header : String) return String is
      Mark  : constant String := "keyId=""";
      First : constant Natural := Ada.Strings.Fixed.Index (Header, Mark);
   begin
      if First = 0 then
         return "";
      end if;
      declare
         From : constant Positive := First + Mark'Length;
         Last : constant Natural :=
           Ada.Strings.Fixed.Index (Header (From .. Header'Last), """");
      begin
         return (if Last = 0 then "" else Header (From .. Last - 1));
      end;
   end Key_Of;

   --  The kind of refusal, as the statistics count it: the error text
   --  Verify_Signature gave, without the actor or the date it names.
   function Refusal_Kind (Error : String) return String is
      function Starts (Prefix : String) return Boolean is
        (Error'Length >= Prefix'Length
         and then Error (Error'First .. Error'First + Prefix'Length - 1)
                  = Prefix);
   begin
      if Starts ("actor request error ") then
         --  The status the key's server answered with ends the text.
         declare
            Space : constant Natural :=
              Ada.Strings.Fixed.Index
                (Error, " ", Going => Ada.Strings.Backward);
         begin
            return "actor-fetch-"
              & Ada.Strings.Fixed.Trim
                  (Error (Space + 1 .. Error'Last), Ada.Strings.Both);
         end;
      elsif Starts ("RSA verify error") then
         return "rsa-verify-failed";
      elsif Starts ("signature date") then
         return "stale-or-bad-date";
      elsif Starts ("signature does not cover") then
         return "missing-signed-headers";
      elsif Starts ("missing 'signature'") then
         return "missing-signature";
      elsif Starts ("bad signature header") then
         return "bad-signature-header";
      elsif Starts ("malformed legacy signature") then
         return "malformed-signature";
      elsif Starts ("malformed Authorization") then
         return "malformed-authorization";
      elsif Starts ("ambiguous") then
         return "ambiguous-signature";
      elsif Starts ("unsupported legacy signature algorithm") then
         return "unsupported-algorithm";
      elsif Starts ("invalid created/expires") then
         return "bad-created-expires";
      elsif Starts ("signed content-length") then
         return "content-length-mismatch";
      elsif Starts ("actor key ownership mismatch") then
         return "key-ownership-mismatch";
      elsif Starts ("signature verification exception") then
         return "verification-exception";
      elsif Error = "" then
         return "no-reason";
      else
         return "other";
      end if;
   end Refusal_Kind;

   --  The actor of a Delete of itself, not verified; "" for anything else.
   function Self_Deleted_Actor (Payload : String) return String is
      use Dasyure_JSON;
   begin
      --  Most of what arrives is no Delete: not read twice.  One written
      --  with escapes passes for something else, and is verified.
      if Ada.Strings.Fixed.Index (Payload, """Delete""") = 0 then
         return "";
      end if;
      --  Read inside the block, where the handler below covers it.
      declare
         Message : constant Value := Read (Payload);
         Actor   : constant String := String_Field (Message, "actor");
         Object  : constant String :=
           (if String_Field (Message, "object") /= ""
            then String_Field (Message, "object")
            else String_Field (Object_Field (Message, "object"), "id"));
      begin
         return
           (if String_Field (Message, "type") = "Delete"
              and then Object = Actor
            then Actor else "");
      end;
   exception
      when others =>
         return "";
   end Self_Deleted_Actor;

   --  The actor of a Delete of itself whose key's server answered 410
   --  Gone; "" for anything else.
   function Gone_Self_Delete (Payload, Error : String) return String is
   begin
      if Refusal_Kind (Error) /= "actor-fetch-410" then
         return "";
      end if;
      declare
         Actor : constant String := Self_Deleted_Actor (Payload);
      begin
         return
           (if Actor /= ""
              and then Dasyure_Inbound_Signature_Helpers.Is_Gone_Key_Error
                (Error, Actor)
            then Actor else "");
      end;
   end Gone_Self_Delete;

   --  A Delete of itself by an account no copy is held of: whoever wrote
   --  it, there is nothing here to delete, and the queue would drop it
   --  (unknown-delete-target).  A copy that cannot be looked for counts as
   --  held.
   function Deletes_Unknown_Self
     (Config        : Dasyure_Server_Config.Server_Config;
      Payload, Path : String) return Boolean
   is
      use type Dasyure_Storage.Object_Probe_Status;
      Actor : constant String := Self_Deleted_Actor (Payload);
   begin
      if Actor = ""
        or else Actor'Length > Dasyure_URL_Helpers.Max_URL_Length
        or else Dasyure_Storage.Probe_Object (Config, Actor)
                  /= Dasyure_Storage.Object_Missing
      then
         return False;
      end if;
      Dasyure_Log.Info_XULF
        (Context => "activitypub.inbound",
         Event   => "accepted",
         Reason  => "unknown-actor-self-delete",
         File    => "src/activitypub/dasyure_activitypub.adb",
         Line    => 1,
         Site    => "xulf-24e887ad-d576-4f2f-a047-78b9f844f989",
         Extra   =>
           Dasyure_Log.Field ("request-path", Path)
           & Dasyure_Log.Field ("actor", Actor)
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields => "request-path,actor,retry");
      return True;
   end Deletes_Unknown_Self;

   --  The stored copy of an account its origin says is gone.
   procedure Forget_Gone_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      Actor, Path : String)
   is
      Had : constant Boolean :=
        Dasyure_Storage.Object_Exists (Config, Actor);
      Removed : constant Boolean :=
        not Had or else Dasyure_Storage.Delete_Object (Config, Actor);
   begin
      if Removed then
         Dasyure_Log.Info_XULF
           (Context => "activitypub.inbound",
            Event   => "accepted",
            Reason  => "gone-actor-self-delete",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 2,
            Site    => "xulf-0ecba0a8-d2fb-4890-b5e4-399a812a22ce",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field ("actor", Actor)
              & Dasyure_Log.Field ("stored", (if Had then "removed" else "none"))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "request-path,actor,stored,retry");
      else
         Dasyure_Log.Error_XULF
           (Context => "activitypub.inbound",
            Event   => "gone-actor-not-removed",
            Reason  => "delete-object-failed",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 3,
            Extra   =>
              Dasyure_Log.Field ("actor", Actor)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "actor,retry");
      end if;
   end Forget_Gone_Actor;

   --  Every refused signature, by kind: most inbox deliveries are refused,
   --  and why was not said anywhere.  INFO, since a refusal is the peer's
   --  doing and scanners send hundreds an hour.
   procedure Log_Refused_Signature
     (Path, Header, Error : String; Transient : Boolean) is
   begin
      Dasyure_Log.Info_XULF
        (Context => "activitypub.inbound",
         Event   => "signature-refused",
         Reason  => Refusal_Kind (Error),
         File    => "src/activitypub/dasyure_activitypub.adb",
         Line    => 1,
         Site    => "xulf-9c6e91f2-71a4-4330-87c6-5a984a2db0f8",
         Extra   =>
           Dasyure_Log.Field ("request-path", Path)
           & Dasyure_Log.Field ("key-id", Key_Of (Header))
           & Dasyure_Log.Field ("error", Error)
           & Dasyure_Log.Field
             ("response", (if Transient then "503" else "401"))
           & Dasyure_Log.Field ("retry", (if Transient then "true" else "false")),
         Required_Fields => "request-path,response,retry");
   end Log_Refused_Signature;

   function Handle_Post_Timed
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      Times   : in out Inbox_Times)
      return Dasyure_HTTP_Response.Data
   is
      UID          : Unbounded_String;
      Rest         : Unbounded_String;
      User         : Dasyure_Storage.User;
      Message      : Dasyure_JSON.Value;
      Verified_Key_ID : Dasyure_Storage.Text;
      Path         : constant String := Dasyure_HTTP_Request.URI (Request);
      Request_Host : constant String :=
        Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "host");
      Alias_Inbox_Request : Boolean := False;
   begin
      if Path = "/webmention-hook" then
         return Handle_Webmention_Hook (Request, Config);
      end if;

      if Split_User_Path (Path, To_String (Config.Prefix), UID, Rest)
        and then To_String (Rest) = "authorize_interaction" then
         --  The acting half, reached only by POST.  A cross-site form
         --  can send the session cookie but cannot set a header, so
         --  demanding the UI header is what separates a request the
         --  user made from one a page elsewhere made for them.  The
         --  matching GET, in Handle_Get, only shows the question.
         if not Dasyure_Storage.Open_User
           (Config, To_String (UID), User)
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF,
               "text/plain");
         end if;

         if not Dasyure_Request_Auth.Web_UI_Authorized
           (Request, User, Config, Require_UI_Header => True)
         then
            return Dasyure_Auth.Unauthorized (User, Config);
         end if;

         declare
            Params : constant Dasyure_HTTP_Parameters.List :=
              Dasyure_HTTP_Request.Parameters (Request);
            Action_Param : constant String :=
              Dasyure_HTTP_Parameters.Get (Params, "action");
            ID_Param     : constant String :=
              Dasyure_HTTP_Parameters.Get (Params, "id");
            Kind : constant Dasyure_ActivityPub_Helpers.Interaction_Action :=
              Dasyure_ActivityPub_Helpers.Parse_Interaction_Action
                (Action_Param);
            Well_Formed  : constant Boolean :=
              Kind /= Dasyure_ActivityPub_Helpers.Interaction_Invalid
              and then ID_Param /= ""
              and then Dasyure_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
                (ID_Param);
            Accepted     : Boolean := False;
         begin
            Dasyure_Log.Debug_XULF
              (Context => "activitypub.authorize_interaction",
               Event   => "request",
               Reason  =>
                 (if Well_Formed then "well-formed-request"
                  else "malformed-request"),
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 914,
               Site    => "xulf-9d2e6f7a-1c4b-4a3e-8b7c-2d5f9a1e6c33",
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("action", Action_Param)
                 & Dasyure_Log.Field ("id", ID_Param)
                 & Dasyure_Log.Field
                     ("well_formed", (if Well_Formed then "true" else "false")),
               Required_Fields => "uid,action,id,well_formed");

            if not Well_Formed then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
            end if;

            case Kind is
               when Dasyure_ActivityPub_Helpers.Interaction_Follow =>
                  Accepted :=
                    Dasyure_Queue.Follow_Actor (Config, User, ID_Param);
               when Dasyure_ActivityPub_Helpers.Interaction_Like =>
                  Accepted :=
                    Dasyure_Queue.Like_Object (Config, User, ID_Param);
               when Dasyure_ActivityPub_Helpers.Interaction_Boost =>
                  Accepted :=
                    Dasyure_Queue.Boost_Object (Config, User, ID_Param);
               when Dasyure_ActivityPub_Helpers.Interaction_Dislike =>
                  Accepted :=
                    Dasyure_Queue.Dislike_Object (Config, User, ID_Param);
               when Dasyure_ActivityPub_Helpers.Interaction_Invalid =>
                  null;
            end case;

            Dasyure_Log.Debug_XULF
              (Context => "activitypub.authorize_interaction",
               Event   => (if Accepted then "accepted" else "rejected"),
               Reason  =>
                 (if Accepted then "interaction-performed"
                  else "interaction-failed"),
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 954,
               Site    => "xulf-4f8b2c6d-7a1e-4b9f-9c3a-6e2d8f1a5b70",
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("action", Action_Param)
                 & Dasyure_Log.Field ("id", ID_Param)
                 & Dasyure_Log.Field
                     ("accepted", (if Accepted then "true" else "false")),
               Required_Fields => "uid,action,id,accepted");

            if Accepted then
               declare
                  On_Success : constant String :=
                    Dasyure_HTTP_Parameters.Get (Params, "on-success");
                  Target : constant String :=
                    (if On_Success = "" then To_String (User.Actor) & "/admin"
                     else To_String (Config.Baseurl) & "/leave?to="
                          & Dasyure_Escaping_Helpers.URL_Query_Encode
                              (On_Success));
                  Result : Dasyure_HTTP_Response.Data :=
                    Dasyure_HTTP_Response.Acknowledge
                      (Dasyure_HTTP_Messages.S303, Target, "text/html; charset=utf-8");
               begin
                  Dasyure_HTTP_Response.Set_Location (Result, Target);
                  return Result;
               end;
            end if;

            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "interaction failed" & ASCII.LF,
               "text/plain");
         end;
      end if;


      if Split_User_Path (Path, To_String (Config.Prefix), UID, Rest)
        and then (To_String (Rest) = "admin"
                  or else Starts_With (To_String (Rest), "admin/"))
      then
         if not Dasyure_Storage.Open_User
           (Config, To_String (UID), User)
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
         end if;

         --  These are plain HTML forms, so they cannot carry the UI
         --  header.  SameSite=Lax already stops a form on another site
         --  from sending the cookie, but not one on a sibling
         --  subdomain, which the browser counts as the same site.  The
         --  browser tells us which it was, and here we listen.
         if Dasyure_Request_Auth.Cross_Site_Request (Request) then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S403, "cross-site" & ASCII.LF,
               "text/plain");
         end if;

         if not Dasyure_Request_Auth.Web_UI_Authorized
           (Request, User, Config)
         then
            return Dasyure_Auth.Unauthorized (User, Config);
         end if;

         if To_String (Rest) = "admin/user-setup/advanced/resettle/key" then
            return Dasyure_UI.Import_Resettling_Key (Request, User, Config);
         elsif To_String (Rest) = "admin/user-setup/advanced/resettle/aka" then
            return Dasyure_UI.Set_Linked_Account (Request, User, Config);
         elsif To_String (Rest) = "admin/user-setup/advanced/resettle/move" then
            return Dasyure_UI.Move_Account (Request, User, Config);
         elsif Starts_With
           (To_String (Rest),
            "admin/settings/"
            & Dasyure_UI_Panels.Layout
                (Dasyure_UI_Panels.Account_Lists).Slug.all & "/")
         then
            declare
               Full  : constant String := To_String (Rest);
               First : constant Positive :=
                 Full'First + 16
                 + Dasyure_UI_Panels.Layout
                     (Dasyure_UI_Panels.Account_Lists).Slug.all'Length;
            begin
               return Dasyure_UI.Import_Account_List
                 (Request, User, Config, Full (First .. Full'Last));
            end;
         elsif To_String (Rest) = "admin/instance-setup" then
            return Dasyure_UI.Save_Instance_Profile
              (Request, User, Config);
         elsif To_String (Rest) =
           "admin/settings/"
           & Dasyure_UI_Panels.Layout (Dasyure_UI_Panels.Groups).Slug.all
           & "/unfollow"
         then
            return Dasyure_UI.Unfollow_Group (Request, User, Config);
         elsif To_String (Rest) =
           "admin/settings/"
           & Dasyure_UI_Panels.Layout (Dasyure_UI_Panels.Groups).Slug.all
           & "/follow"
         then
            return Dasyure_UI.Follow_Group (Request, User, Config);
         elsif Starts_With (To_String (Rest), "admin/settings/") then
            --  The panel is the address, resolved against the table.
            --  It is what tells the save which fields this form owns,
            --  and it comes from the router rather than from the form
            --  -- a page cannot claim to be a page it is not.
            declare
               Full  : constant String := To_String (Rest);
               Found : Boolean;
               Which : Dasyure_UI_Panels.Panel;
            begin
               Dasyure_UI_Panels.Resolve
                 (Full (Full'First + 15 .. Full'Last), Found, Which);
               if Found
                 and then Which in Dasyure_UI_Panels.Remote_Users
                                 | Dasyure_UI_Panels.Remote_Instances
               then
                  --  Each refuses for itself whoever may not change it.
                  return Dasyure_UI.Save_Policy
                    (Request, User, Config,
                     Instance =>
                       Dasyure_UI_Panels."="
                         (Which, Dasyure_UI_Panels.Remote_Instances));
               end if;
               if Found and then Which in Dasyure_UI_Panels.Users then
                  --  Its own form, and its own refusal inside: adding
                  --  and removing accounts is not a settings field.
                  return Dasyure_UI.Save_Users (Request, User, Config);
               end if;
               if Found and then Which in Dasyure_UI_Panels.Feeds then
                  return Dasyure_UI.Save_Feeds (Request, User, Config);
               end if;
               if not Found
                 or else Which not in Dasyure_UI_Panels.Form_Panel
               then
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF,
                     "text/plain");
               end if;
               return Dasyure_UI.Save_Settings
                 (Request, User, Config, Which => Which);
            end;
         elsif To_String (Rest) = "admin/user-setup"
           or else To_String (Rest) = "admin/user-setup/advanced"
         then
            return Dasyure_UI.Save_Settings (Request, User, Config);
         else
            --  Named, not assumed.  This was an else that sent every
            --  unrecognised admin POST to Save_Settings, which was
            --  harmless only while the gate above listed the four
            --  paths that could reach it.
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF,
               "text/plain");
         end if;
      end if;

      declare
         User_Path : constant Boolean :=
           Split_User_Path (Path, To_String (Config.Prefix), UID, Rest);
         Is_Inbox_Path : constant Boolean :=
           Path = "/shared-inbox"
           or else Path = "/inbox"
           or else (User_Path and then To_String (Rest) = "inbox");
         Canonical_Host : constant String := To_String (Config.Host);
         Canonical_Request : constant Boolean :=
           Dasyure_HTTP_In_Helpers.Is_Canonical_ActivityPub_Host
             (Request_Host, Canonical_Host);
         Alias_Request : Boolean := False;
      begin
         if Is_Inbox_Path and then not Canonical_Request then
            if Path = "/shared-inbox" or else Path = "/inbox" then
               Alias_Request :=
                 Dasyure_Webfinger_Aliases.Host_Is_Configured_Alias
                   (Config, Request_Host);
            elsif User_Path then
               declare
                  Alias_Owner : Dasyure_Storage.User;
               begin
                  Alias_Request := Dasyure_Webfinger_Aliases.Resolve
                    (Config,
                     To_String (UID) & "@"
                     & Dasyure_URL_Helpers.Normalize_Host (Request_Host),
                     Alias_Owner);
               end;
            end if;
         end if;
         Alias_Inbox_Request := Is_Inbox_Path and then Alias_Request;

         if Is_Inbox_Path
           and then not Canonical_Request
           and then not Alias_Request
         then
            Dasyure_Log.Info_XULF
              (Context => "activitypub.post",
               Event   => "reject",
               Reason  => "non-canonical-inbox-host",
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 1544,
               Site    => "xulf-78b3b892-9be9-4a11-8427-30f4b0cad806",
               Extra   =>
                 Dasyure_Log.Field ("action", "reject")
                 & Dasyure_Log.Field ("request-path", Path)
                 & Dasyure_Log.Field
                   ("request-host",
                    (if Request_Host = "" then "missing" else Request_Host))
                 & Dasyure_Log.Field ("canonical-host", Canonical_Host)
                 & Dasyure_Log.Field ("response", 421)
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,request-path,request-host,canonical-host,response,"
                 & "retry");
            return Problem (Dasyure_HTTP_Messages.S421, "misdirected request");
         end if;
      end;

      declare
         Content_Encoding : constant String :=
           Ada.Characters.Handling.To_Lower
             (Ada.Strings.Fixed.Trim
                (Dasyure_HTTP_Fields.Get_Values
                   (Dasyure_HTTP_Request.Header (Request), "content-encoding"),
                 Ada.Strings.Both));
         Inbound_Check : constant Inbound_Check_Result :=
           Dasyure_HTTP_In_Boundary.Check_Request_Body
             (Request,
              Dasyure_HTTP_In_Helpers.ActivityPub_JSON_Request,
              "activitypub.post",
              "presentation",
              Allow_Empty => False);
      begin
         if Content_Encoding /= "" and then Content_Encoding /= "identity" then
            return Problem (Dasyure_HTTP_Messages.S415, "unsupported content encoding");
         end if;
         if not Dasyure_HTTP_In_Helpers.Inbound_Accepted (Inbound_Check) then
            case Inbound_Check.Status is
               when Dasyure_HTTP_In_Helpers.Inbound_Missing_Content_Type =>
                  return Problem (Dasyure_HTTP_Messages.S415, "no content-type");
               when Dasyure_HTTP_In_Helpers.Inbound_Empty_Body =>
                  return Problem (Dasyure_HTTP_Messages.S400, "JSON error");
               when Dasyure_HTTP_In_Helpers.Inbound_Too_Large =>
                  return Problem (Dasyure_HTTP_Messages.S413, "body too large");
               when others =>
                  return Problem (Dasyure_HTTP_Messages.S415, "unsupported content type");
            end case;
         end if;
      end;

      if Dasyure_HTTP_Request.Content_Length (Request) > 0
        and then Dasyure_HTTP_Request.Binary_Size (Request) = 0
      then
         Dasyure_Log.Debug_XULF
           (Context => "activitypub.post",
            Event   => "waiting-body",
            Reason  => "aws-expects-continue",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1208,
            Site    => "xulf-5c771e6e-8e54-418c-9c4b-03fdbc76e209",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field
                ("content-length",
                 Integer (Dasyure_HTTP_Request.Content_Length (Request)))
              & Dasyure_Log.Field
                ("binary-size", Integer (Dasyure_HTTP_Request.Binary_Size (Request))),
            Required_Fields => "request-path,content-length,binary-size");
         return Dasyure_HTTP_Response.Continue;
      end if;

      declare
         Payload : constant String :=
           To_String (Dasyure_HTTP_Request.Binary_Data (Request));
         Lexical : constant Dasyure_JSON_Lexical_Boundary.Scan_Report :=
           Dasyure_JSON_Lexical_Boundary.Scan_Object
             (Payload, Dasyure_JSON_Lexical_Boundary.ActivityPub_Document);
         Host_Header : constant String :=
           Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "host");
         Digest_Header : constant String :=
           Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "digest");
         Signature_Header : constant String :=
           Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "signature");
         Date_Header : constant String :=
           Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "date");
      begin
         Dasyure_Log.Debug_XULF
           (Context => "activitypub.post",
            Event   => "body",
            Reason  => "payload-read",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1225,
            Site    => "xulf-2c9d43a9-1879-4547-99cf-c0180d195711",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field
                ("content-type", Dasyure_HTTP_Request.Content_Type (Request))
              & Dasyure_Log.Field
                ("content-length",
                 Integer (Dasyure_HTTP_Request.Content_Length (Request)))
              & Dasyure_Log.Field ("payload-bytes", Payload'Length),
            Required_Fields =>
              "request-path,content-type,content-length,payload-bytes");
         Dasyure_Log.Debug_XULF
           (Context => "activitypub.post",
            Event   => "headers",
            Reason  => "signature-header-presence",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1235,
            Site    => "xulf-53e4f199-9fa0-4029-8b3b-92db33cdcf0b",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field
                ("host", (if Host_Header = "" then "missing" else Host_Header))
              & Dasyure_Log.Field
                ("date", (if Date_Header = "" then "missing" else "present"))
              & Dasyure_Log.Field
                ("digest", (if Digest_Header = "" then "missing" else "present"))
              & Dasyure_Log.Field
                ("signature",
                 (if Signature_Header = "" then "missing" else "present")),
            Required_Fields => "request-path,host,date,digest,signature");

         if Lexical.Status /= Dasyure_JSON_Lexical_Boundary.Scan_OK then
            Dasyure_Log.Info_XULF
              (Context => "activitypub.post",
               Event   => "reject",
               Reason  => "strict-json-boundary",
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 1,
               Site    => "xulf-acde40e1-f5d2-497c-a42d-c401d50844f2",
               Extra   =>
                 Dasyure_Log.Field ("request-path", Path)
                 & Dasyure_Log.Field
                   ("lexical-result",
                    Dasyure_JSON_Lexical_Boundary.Scan_Status'Image
                      (Lexical.Status))
                 & Dasyure_Log.Field ("payload-bytes", Payload'Length)
                 & Dasyure_Log.Field ("response", 400)
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "request-path,lexical-result,payload-bytes,response,retry");
            return Problem (Dasyure_HTTP_Messages.S400, "invalid JSON");
         end if;

         if not Digest_Header_Matches (Request, Payload) then
            --  A border rejection must say so: the sender sees only a 401.
            Dasyure_Log.Info_XULF
              (Context => "activitypub.post",
               Event   => "rejected",
               Reason  => "digest-mismatch",
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 1,
               Site    => "xulf-7a41c9e2-5d3b-4f86-9e0c-2b8d6a3f1c57",
               Extra   =>
                 Dasyure_Log.Field ("request-path", Path)
                 & Dasyure_Log.Field ("payload-bytes", Payload'Length)
                 & Dasyure_Log.Field ("response", 401)
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields => "request-path,payload-bytes,response,retry");
            return Problem (Dasyure_HTTP_Messages.S401, "bad digest");
         end if;

         --  Before the signature: while a server deletes an account the
         --  account's page, which has the key, does not answer, and every
         --  such Delete got a 503 and came back for hours.
         if Deletes_Unknown_Self (Config, Payload, Path) then
            return Accepted ("application/activity+json");
         end if;

         Times.Signature_Start := Ada.Calendar.Clock;
         declare
            Request_Data : constant Dasyure_JSON.Value :=
              Dasyure_HTTP_In_Boundary.ActivityPub_Request_Snapshot
                (Request, Payload);
            Error : Dasyure_Storage.Text;
            Verification : constant
              Dasyure_S2S_HTTP.Signature_Verification_Result :=
                Dasyure_S2S_HTTP.Verify_Signature
                  (Config,
                   Request_Data,
                   Verified_Key_ID,
                   Error,
                   Fetch_UID =>
                     (if To_String (Rest) = "inbox"
                      then To_String (UID) else ""));
         begin
            Times.Signature := Ada.Calendar.Clock - Times.Signature_Start;
            Times.Key_ID := To_Unbounded_String
              (Dasyure_HTTP_Request.Header (Request, "Signature"));
            Times.Key_Error := To_Unbounded_String (To_String (Error));
            --  An account deleted at its origin says so with a Delete of
            --  itself, signed with the key its server no longer gives
            --  (410 Gone).  It cannot be verified, and refused it came back
            --  for days, twice each time (both signature schemes): taken
            --  as what its origin already says, the account is gone here
            --  too, and the sender stops.
            if Verification = Dasyure_S2S_HTTP.Signature_Invalid then
               declare
                  Gone : constant String :=
                    Gone_Self_Delete (Payload, To_String (Error));
               begin
                  if Gone /= "" then
                     Forget_Gone_Actor (Config, Gone, Path);
                     return Accepted ("application/activity+json");
                  end if;
               end;
            end if;
            if Verification /= Dasyure_S2S_HTTP.Signature_Verified then
               Log_Refused_Signature
                 (Path      => Path,
                  Header    => To_String (Times.Key_ID),
                  Error     => To_String (Error),
                  Transient =>
                    Verification = Dasyure_S2S_HTTP.Signature_Transient);
            end if;
            if Verification = Dasyure_S2S_HTTP.Signature_Transient then
               return Problem (Dasyure_HTTP_Messages.S503, "signature verification temporarily unavailable");
            elsif Verification /= Dasyure_S2S_HTTP.Signature_Verified then
               return Problem (Dasyure_HTTP_Messages.S401, "bad signature");
            end if;
            Dasyure_Followers_Sync.Note
              (Config, Request_Data, To_String (Verified_Key_ID));
         end;

         begin
            Message := Dasyure_JSON.Read (Payload);
         exception
            when others =>
               Dasyure_Log.Info_XULF
                 (Context => "activitypub.post",
                  Event   => "reject",
                  Reason  => "json-parse-error",
                  File    => "src/activitypub/dasyure_activitypub.adb",
                  Line    => 1251,
                  Site    => "xulf-6880b3a9-75c3-4a83-8460-4bfe068de1ab",
                  Extra   =>
                    Dasyure_Log.Field ("request-path", Path)
                    & Dasyure_Log.Field ("response", 400)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "request-path,response,retry");
               return Problem (Dasyure_HTTP_Messages.S400, "JSON error");
         end;
      end;

      if Dasyure_JSON.Kind (Message) /= Dasyure_JSON.Object_Value then
         Dasyure_Log.Info_XULF
           (Context => "activitypub.post",
            Event   => "reject",
            Reason  => "json-not-object",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1259,
            Site    => "xulf-89bce7e2-e51c-43d7-bb83-3d65be99bf26",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field ("response", 400)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "request-path,response,retry");
         return Problem (Dasyure_HTTP_Messages.S400, "JSON error");
      end if;

      declare
         ID : constant String := Message_String_Field (Message, "id");
         Actor : constant String := Message_String_Field (Message, "actor");
         Type_Name : constant String :=
           Message_String_Field (Message, "type");
      begin
         Dasyure_Log.Debug_XULF
           (Context => "activitypub.inbound",
            Event   => "received",
            Reason  => "activity-object-parsed",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1271,
            Site    => "xulf-e5959c4d-d944-459c-bdeb-108c59a52d05",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field
                ("type", (if Type_Name = "" then "missing" else Type_Name))
              & Dasyure_Log.Field
                ("actor", (if Actor = "" then "missing" else Actor))
              & Dasyure_Log.Field
                ("id", (if ID = "" then "missing" else ID)),
            Required_Fields => "request-path,type,actor,id");

      end;

      if Path = "/shared-inbox" or else Path = "/inbox"
        or else Alias_Inbox_Request
      then
         declare
            Object : constant Dasyure_JSON.Value :=
              Object_Field (Message, "object");
               Audience : constant
                 Dasyure_Inbound_Disposition_Helpers.Audience_Class :=
                   Inbound_Audience (Message, Object);
               Plan : constant Dasyure_Inbound_Disposition_Helpers
                 .Disposition_Plan :=
                   Dasyure_Inbound_Disposition_Helpers.Decide
                     ((Stage => Dasyure_Inbound_Disposition_Helpers
                                  .Global_S2S_Routing,
                       Authority =>
                         (if Alias_Inbox_Request
                          then Dasyure_Inbound_Disposition_Helpers
                            .Alias_Authority
                          else Dasyure_Inbound_Disposition_Helpers
                            .Canonical_Authority),
                       Activity => Dasyure_Inbound_Disposition_Helpers
                         .Classify_Activity
                           (Message_String_Field (Message, "type")),
                       Structurally_Valid => True,
                       Already_Processed => False,
                       Audience => Audience,
                       Targets_Local_Alias =>
                         Dasyure_Webfinger_Aliases
                           .Activity_Targets_Configured_Alias
                             (Config, Message),
                       Relevant_To_Local_User => False,
                       Explicit_Local_Citation => False,
                       Manually_Nuked_Instance => False,
                       Automatically_Nuked => False,
                       Serious_Activity => True,
                       Opaque_Signal_Allowed => True,
                       Has_Parent => False));
               Preflight : Dasyure_Queue.Inbound_Preflight_Result;
            begin
               if Alias_Inbox_Request
                 and then Plan.Outcome =
                 Dasyure_Inbound_Disposition_Helpers.Rejected
               then
                  Dasyure_Log.Info_XULF
                    (Context => "activitypub.inbound",
                     Event   => "reject",
                     Reason  =>
                       (if Plan.Reason = Dasyure_Inbound_Disposition_Helpers
                            .Private_Alias_Activity
                        then "non-public-alias-activity"
                        elsif Plan.Reason =
                          Dasyure_Inbound_Disposition_Helpers
                            .Alias_Not_Targeted
                        then "alias-host-without-alias-recipient"
                        else "unsupported-alias-activity"),
                     File    => "src/activitypub/dasyure_activitypub.adb",
                     Line    => 1,
                     Site    => "xulf-360bf111-9081-49cb-b66b-afc501f74434",
                     Extra   =>
                       Dasyure_Log.Field ("action", "reject")
                       & Dasyure_Log.Field ("request-path", Path)
                       & Dasyure_Log.Field ("request-host", Request_Host)
                       & Dasyure_Log.Field
                         ("activity-type",
                          Message_String_Field (Message, "type"))
                       & Dasyure_Log.Field
                         ("activity-id", Message_String_Field (Message, "id"))
                       & Dasyure_Log.Field
                         ("audience",
                          Dasyure_Inbound_Disposition_Helpers
                            .Audience_Class'Image (Audience))
                       & Dasyure_Log.Field ("response", 403)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,request-path,request-host,activity-type,"
                       & "activity-id,audience,response,retry");
                  return Blocked_Forbidden;
               end if;

               Preflight := Dasyure_Queue.Inbound_Preflight
                 (Config, Message);
               if Preflight = Dasyure_Queue.Inbound_Transient then
                  Dasyure_Log.Info_XULF
                    (Context => "activitypub.inbound",
                     Event   => "defer",
                     Reason  => "destination-preflight-transient",
                     File    => "src/activitypub/dasyure_activitypub.adb",
                     Line    => 1,
                     Site    => "xulf-83d580d2-ad3e-459b-aefd-444482a674dd",
                     Extra   =>
                       Dasyure_Log.Field ("action", "reject-before-spool")
                       & Dasyure_Log.Field ("request-path", Path)
                       & Dasyure_Log.Field ("request-host", Request_Host)
                       & Dasyure_Log.Field
                         ("activity-type",
                          Message_String_Field (Message, "type"))
                       & Dasyure_Log.Field
                         ("activity-id", Message_String_Field (Message, "id"))
                       & Dasyure_Log.Field ("response", 503)
                       & Dasyure_Log.Field ("retry", "true"),
                     Required_Fields =>
                       "action,request-path,request-host,activity-type,"
                       & "activity-id,response,retry");
                  return Problem (Dasyure_HTTP_Messages.S503, "inbox routing temporarily unavailable");
               elsif Preflight = Dasyure_Queue.Inbound_Reject
                 and then Own_Activity (Config, Message)
               then
                  --  Our own fanout posts every non-Create activity through
                  --  this shared inbox for its local effects.  When none of
                  --  its recipients is local there is nothing to apply: that
                  --  is not an error to report back to ourselves.
                  Dasyure_Log.Info_XULF
                    (Context => "activitypub.inbound",
                     Event   => "accepted",
                     Reason  => "own-activity-no-local-destination",
                     File    => "src/activitypub/dasyure_activitypub.adb",
                     Line    => 1,
                     Site    => "xulf-6c2e8b47-9a1d-4f35-b8e6-3d7a5c9f2e18",
                     Extra   =>
                       Dasyure_Log.Field ("action", "accept-noop")
                       & Dasyure_Log.Field ("request-path", Path)
                       & Dasyure_Log.Field
                         ("activity-type",
                          Message_String_Field (Message, "type"))
                       & Dasyure_Log.Field
                         ("activity-id", Message_String_Field (Message, "id"))
                       & Dasyure_Log.Field ("response", 202)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,request-path,activity-type,activity-id,response,retry");
                  return Problem (Dasyure_HTTP_Messages.S202, "accepted");
               elsif Preflight = Dasyure_Queue.Inbound_Reject then
                  Dasyure_Log.Info_XULF
                    (Context => "activitypub.inbound",
                     Event   => "reject",
                     Reason  => "no-applicable-destination",
                     File    => "src/activitypub/dasyure_activitypub.adb",
                     Line    => 1,
                     Site    => "xulf-93b1de15-33d0-47fb-a82f-a79683e87993",
                     Extra   =>
                       Dasyure_Log.Field ("action", "reject-before-spool")
                       & Dasyure_Log.Field ("request-path", Path)
                       & Dasyure_Log.Field ("request-host", Request_Host)
                       & Dasyure_Log.Field
                         ("activity-type",
                          Message_String_Field (Message, "type"))
                       & Dasyure_Log.Field
                         ("activity-id", Message_String_Field (Message, "id"))
                       & Dasyure_Log.Field ("response", 422)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,request-path,request-host,activity-type,"
                       & "activity-id,response,retry");
                  return Problem
           (Dasyure_HTTP_Messages.S422, "no applicable destination",
            "no-applicable-addressees");
               else
                  declare
                     Published : Dasyure_Queue_Publisher
                       .Verified_Input_Status;
                     Durable_Request : constant Dasyure_JSON.Value :=
                       Dasyure_HTTP_In_Boundary
                         .Durable_ActivityPub_Request_Snapshot (Request);
                     Spool_Start : constant Ada.Calendar.Time := Ada.Calendar.Clock;
                  begin
                     Dasyure_Queue_Publisher.Publish_Verified_Input
                       (Base            => To_String (Config.Basedir),
                        UID             => "",
                        Raw_Body        => To_String
                          (Dasyure_HTTP_Request.Binary_Data (Request)),
                        Request         => Durable_Request,
                        Verified_Key_ID => To_String (Verified_Key_ID),
                        Activity_ID     => Message_String_Field
                          (Message, "id"),
                        Status          => Published);
                     Times.Spool := Ada.Calendar.Clock - Spool_Start;
                     Dasyure_Log.Debug_XULF
                       (Context => "activitypub.inbound",
                        Event   => "spool-time",
                        Reason  => Dasyure_Queue_Publisher
                          .Verified_Input_Status'Image (Published),
                        File    => "src/activitypub/dasyure_activitypub.adb",
                        Line    => 3,
                        Site    => "xulf-6e1a9c47-2b80-4d35-9f6c-1a7e3d0b8c52",
                        Extra   =>
                          Dasyure_Log.Field
                            ("spool-ms", Natural (Times.Spool * 1000.0))
                          & Dasyure_Log.Field
                            ("activity-id", Message_String_Field (Message, "id"))
                          & Dasyure_Log.Field
                            ("journal-fsync-ms",
                             Dasyure_Spool_Journal.Last_Fsync_Ms)
                          & Dasyure_Log.Field
                            ("journal-waiters",
                             Dasyure_Spool_IO.V2.Journal_Waiters_Now)
                          & Dasyure_Log.Field ("retry", "false"),
                        Required_Fields => "spool-ms,activity-id,retry");
                     if not Durable_Input_Accepted (Published) then
                        return Durable_Input_Response
                          (Published, "text/html; charset=utf-8");
                     end if;
                  end;
            Dasyure_Stats.Count_Inbound
              (Dasyure_URL_Helpers.Normalize_Host
                 (Dasyure_URL_Helpers.Hostname_From_URL
                    (Message_String_Field (Message, "actor"))),
               Message_String_Field (Message, "id"), Path);
            Dasyure_Log.Info_XULF
              (Context => "activitypub.inbound",
               Event   => "accepted",
               Reason  => "queued-shared-inbox",
               File    => "src/activitypub/dasyure_activitypub.adb",
               Line    => 1301,
               Site    => "xulf-4b13f367-be36-49af-9d7c-a5c942bfc9a4",
               Extra   =>
                 Dasyure_Log.Field ("queue", "shared-inbox")
                 & Dasyure_Log.Field ("request-path", Path)
                 & Dasyure_Log.Field
                   ("type", Message_String_Field (Message, "type"))
                 & Dasyure_Log.Field
                   ("actor", Message_String_Field (Message, "actor"))
                 & Dasyure_Log.Field ("id", Message_String_Field (Message, "id")),
               Required_Fields => "queue,request-path,type,actor,id");
                  return Accepted ("text/html; charset=utf-8");
               end if;
         end;
      end if;

      if not Split_User_Path (Path, To_String (Config.Prefix), UID, Rest)
        or else To_String (Rest) /= "inbox"
      then
         Dasyure_Log.Info_XULF
           (Context => "activitypub.post",
            Event   => "reject",
            Reason  => "unsupported-path",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1319,
            Site    => "xulf-635ed4a0-21f8-4c0b-90ba-39844d37cd5f",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field
                ("uid", (if To_String (UID) = "" then "n/a" else To_String (UID)))
              & Dasyure_Log.Field
                ("response", (if To_String (UID) = "" then 400 else 404))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "request-path,uid,response,retry");
         if To_String (UID) = "" then
            return HTML_Bad_Request;
         else
            return HTML_Not_Found;
         end if;
      end if;

      if not Dasyure_Storage.Open_User (Config, To_String (UID), User) then
         Dasyure_Log.Info_XULF
           (Context => "activitypub.post",
            Event   => "reject",
            Reason  =>
              (if Grave_Exists (Config, To_String (UID))
               then "gone-user"
               else "unknown-user"),
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1329,
            Site    => "xulf-971a6fb9-68f0-432d-ab9c-c5bc1c125690",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field ("uid", To_String (UID))
              & Dasyure_Log.Field
                ("response",
                 (if Grave_Exists (Config, To_String (UID)) then 410 else 404))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "request-path,uid,response,retry");
         if Grave_Exists (Config, To_String (UID)) then
            return HTML_Gone;
         else
            return HTML_Not_Found;
         end if;
      end if;

      declare
         Preflight : Dasyure_Queue.Inbound_Preflight_Result;
         Object : constant Dasyure_JSON.Value :=
           Object_Field (Message, "object");
         Federated_Public : constant Boolean :=
           Inbound_Audience (Message, Object) =
             Dasyure_Inbound_Disposition_Helpers.Public_Audience;
         Published : Dasyure_Queue_Publisher.Verified_Input_Status;
      begin
      Preflight := Dasyure_Queue.Inbound_Preflight
        (Config, Message, To_String (User.UID));
      if Preflight = Dasyure_Queue.Inbound_Transient then
         Dasyure_Log.Info_XULF
           (Context => "activitypub.inbound",
            Event   => "defer",
            Reason  => "destination-preflight-transient",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1,
            Site    => "xulf-a67312f6-7df1-4b70-a411-bcfe8b53ac33",
            Extra   =>
              Dasyure_Log.Field ("action", "reject-before-spool")
              & Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field ("request-host", Request_Host)
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("activity-type", Message_String_Field (Message, "type"))
              & Dasyure_Log.Field
                ("activity-id", Message_String_Field (Message, "id"))
              & Dasyure_Log.Field ("response", 503)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields =>
              "action,request-path,request-host,uid,activity-type,"
              & "activity-id,response,retry");
         return Problem (Dasyure_HTTP_Messages.S503, "inbox routing temporarily unavailable");
      elsif Preflight = Dasyure_Queue.Inbound_Reject then
         Dasyure_Log.Info_XULF
           (Context => "activitypub.inbound",
            Event   => "reject",
            Reason  => "no-applicable-destination",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1,
            Site    => "xulf-18128f33-292c-4d5e-a181-552f77109463",
            Extra   =>
              Dasyure_Log.Field ("action", "reject-before-spool")
              & Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field ("request-host", Request_Host)
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("activity-type", Message_String_Field (Message, "type"))
              & Dasyure_Log.Field
                ("activity-id", Message_String_Field (Message, "id"))
              & Dasyure_Log.Field ("response", 422)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,request-path,request-host,uid,activity-type,"
              & "activity-id,response,retry");
         --  Written to User as to a follower: a follow lost on our side.
         Dasyure_Graph_Repair.Count_Stranger
           (Config, User, Message, To_String (Verified_Key_ID));
         return Problem
           (Dasyure_HTTP_Messages.S422, "no applicable destination",
            "no-applicable-addressees");
      else
         Times.Spool_Start := Ada.Calendar.Clock;
         Dasyure_Queue_Publisher.Publish_Verified_Input
           (Base            => To_String (Config.Basedir),
            UID             =>
              (if Federated_Public then "" else To_String (User.UID)),
            Raw_Body        => To_String (Dasyure_HTTP_Request.Binary_Data (Request)),
            Request         => Dasyure_HTTP_In_Boundary
              .Durable_ActivityPub_Request_Snapshot (Request),
            Verified_Key_ID => To_String (Verified_Key_ID),
            Activity_ID     => Message_String_Field (Message, "id"),
            Status          => Published);
         Times.Spool := Ada.Calendar.Clock - Times.Spool_Start;
         --  The spool's share of this answer, for the smoke's bound on
         --  it (doc/spool-memory.md, "What HTTP answers").
         Dasyure_Log.Debug_XULF
           (Context => "activitypub.inbound",
            Event   => "spool-time",
            Reason  => Dasyure_Queue_Publisher.Verified_Input_Status'Image
                         (Published),
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 2,
            Site    => "xulf-3b7d0e64-1f28-4a95-8c3e-6d2a9f1b5c70",
            Extra   =>
              Dasyure_Log.Field
                ("spool-ms", Natural (Times.Spool * 1000.0))
              & Dasyure_Log.Field
                ("activity-id", Message_String_Field (Message, "id"))
              & Dasyure_Log.Field
                ("journal-fsync-ms", Dasyure_Spool_Journal.Last_Fsync_Ms)
              & Dasyure_Log.Field
                ("journal-waiters", Dasyure_Spool_IO.V2.Journal_Waiters_Now)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "spool-ms,activity-id,retry");
      end if;

      if Durable_Input_Accepted (Published) then
         Dasyure_Stats.Count_Inbound
           (Dasyure_URL_Helpers.Normalize_Host
              (Dasyure_URL_Helpers.Hostname_From_URL
                 (Message_String_Field (Message, "actor"))),
            Message_String_Field (Message, "id"), Path);
         Dasyure_Log.Info_XULF
           (Context => "activitypub.inbound",
            Event   => "accepted",
            Reason  => "queued-user-inbox",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1364,
            Site    => "xulf-224b16d1-ea20-4579-b590-18c82f85db51",
            Extra   =>
              Dasyure_Log.Field
                ("queue", (if Federated_Public then "shared-inbox" else "user"))
              & Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field ("uid", To_String (UID))
              & Dasyure_Log.Field
                ("type", Message_String_Field (Message, "type"))
              & Dasyure_Log.Field
                ("actor", Message_String_Field (Message, "actor"))
              & Dasyure_Log.Field ("id", Message_String_Field (Message, "id")),
            Required_Fields => "queue,request-path,uid,type,actor,id");
         return Accepted ("application/activity+json");
      end if;
      return Durable_Input_Response (Published, "application/activity+json");
      end;
   end Handle_Post_Timed;

   --  A delivery whose sender waited long for our answer is told, with
   --  where the time went: a sender that gives up resends what we had
   --  already taken, and that is the duplicates on the statistics page.
   Slow_Inbox : constant Duration := 5.0;

   function Handle_Post
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Start : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Times : Inbox_Times;
      Reply : constant Dasyure_HTTP_Response.Data :=
        Handle_Post_Timed (Request, Config, Times);
      Took  : constant Duration := Ada.Calendar.Clock - Start;

      function Seconds (Value : Duration) return String is
        (Ada.Strings.Fixed.Trim (Duration'Image (Value), Ada.Strings.Both));

   begin
      --  Every delivery not taken leaves a line, whoever refused it:
      --  where the refusal has its own line this one names the answer;
      --  where it has none, this is the only trace.  A refused signature
      --  has its own (signature-refused).
      if Integer (Dasyure_HTTP_Response.Status_Code (Reply)) not in 200 .. 299
        and then Length (Times.Key_Error) = 0
      then
         Dasyure_Log.Info_XULF
           (Context => "activitypub.post",
            Event   => "refused",
            Reason  => "status-"
              & Ada.Strings.Fixed.Trim
                  (Integer'Image
                     (Integer (Dasyure_HTTP_Response.Status_Code (Reply))),
                   Ada.Strings.Both),
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1,
            Site    => "xulf-637ae5e0-4308-4a98-8846-20afc3f6524b",
            Extra   =>
              Dasyure_Log.Field ("request-path", Dasyure_HTTP_Request.URI (Request))
              & Dasyure_Log.Field ("key-id", Key_Of (To_String (Times.Key_ID)))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "request-path,retry");
      end if;
      if Took > Slow_Inbox then
         Dasyure_Log.Warn_XULF
           (Context => "activitypub.post",
            Event   => "slow-answer",
            Reason  => "inbox-took-long",
            File    => "src/activitypub/dasyure_activitypub.adb",
            Line    => 1,
            Site    => "xulf-2d7f4b18-9a63-4e05-8c1b-6e3a9d5f2c47",
            Extra   =>
              Dasyure_Log.Field ("request-path", Dasyure_HTTP_Request.URI (Request))
              & Dasyure_Log.Field ("seconds", Seconds (Took))
              & Dasyure_Log.Field ("signature-seconds", Seconds (Times.Signature))
              & Dasyure_Log.Field ("spool-seconds", Seconds (Times.Spool))
              & Dasyure_Log.Field
                ("other-seconds", Seconds (Took - Times.Signature - Times.Spool))
              & Dasyure_Log.Field ("key-id", Key_Of (To_String (Times.Key_ID)))
              & Dasyure_Log.Field ("signature-error", To_String (Times.Key_Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "request-path,seconds,signature-seconds,spool-seconds,other-seconds,retry");
      end if;
      return Reply;
   end Handle_Post;
end Dasyure_ActivityPub;
