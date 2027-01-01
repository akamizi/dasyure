with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Directories;
with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Containers.Indefinite_Vectors;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Dasyure_Addressing;
with Dasyure_Purge;
with Dasyure_Quote_Consent;
with Dasyure_Remote_Policy_Rows;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;

with GNAT.MD5;
with GNAT.Regpat;

with Dasyure_Fetch_Pool;
with Dasyure_Account_Block_Helpers;
with Dasyure_ActivityPub_Helpers;
with Dasyure_Thread_Backfill;
with Dasyure_Timeline_Helpers;
with Dasyure_Instance_Auto_Block;
with Dasyure_Instance_Health_Helpers;
with Dasyure_Federated_View;
with Dasyure_FS;
with Dasyure_FS_Helpers;
with Dasyure_Follow_Maturity;
with Dasyure_Follow_Maturity_Helpers;
with Dasyure_Feeds;
with Dasyure_Counter_Delivery;
with Dasyure_Graph_Repair;
with Dasyure_Groups.Federation;
with Dasyure_Group_Port;
with Dasyure_Instance_Policy_Helpers;
with Dasyure_Instance_Policy_Probe;
with Dasyure_Inbound_Disposition_Helpers;
with Dasyure_Inbound_Signature_Helpers;
with Dasyure_Log;
with Dasyure_Markdown_Render;
with Dasyure_Local_Delivery;
with Dasyure_Local_Delivery_Emission_Helpers;
with Dasyure_Local_Delivery_Helpers;
with Dasyure_Timeline_Index;
with Dasyure_Actor;
with Dasyure_Emoji_Content;
with Dasyure_Remote_Emoji_Content;
with Dasyure_Note_Audience_Helpers;
with Dasyure_Queue_Worker_Helpers;
with Dasyure_Queue_Publisher;
with Dasyure_Queue_Common;
with Dasyure_Queue_Webmention;
with Dasyure_S2S_HTTP;
with Dasyure_String_Helpers;
with Dasyure_Content_Type_Helpers;
with Dasyure_Html_Sanitizer_Helpers;
with Dasyure_Delete_Evidence;
with Dasyure_Delete_Evidence_Helpers;
with Dasyure_Durable_Spool.V2;
with Dasyure_Escaping_Helpers;
with Dasyure_Language_Helpers;
with Dasyure_Spool_Envelope.V2;
with Dasyure_Requested_Content_Helpers;
with Dasyure_Spool_Envelope_Helpers;
with Dasyure_Spool_Helpers;
with Dasyure_Audience;
with Dasyure_Spool_Gauges;
with Dasyure_Spool_V2_Runtime;
with Dasyure_Status_Projection;
with Dasyure_Stats;
with Dasyure_Status_Projection.Timeline;
with Dasyure_Number_Format_Helpers;
with Dasyure_Timeline_Privacy_Helpers;
with Dasyure_URL_Helpers;
with Dasyure_Webfinger_Aliases;
with Dasyure_Remote_Failure;

package body Dasyure_Queue is
   use Ada.Strings.Unbounded;
   use Dasyure_String_Helpers;
   use type Dasyure_Note_Audience_Helpers.Audience_Bucket;
   use type Dasyure_Spool_Helpers.Job_Result;
   use type Dasyure_Instance_Policy_Helpers.Opaque_Activity_Action;
   use type Dasyure_Inbound_Disposition_Helpers.Activity_Class;
   use type Dasyure_Inbound_Disposition_Helpers.Audience_Class;
   use type Dasyure_Inbound_Disposition_Helpers.Terminal_Outcome;
   use type Dasyure_Local_Delivery.Apply_Status;
   use type Dasyure_Local_Delivery.Decode_Status;
   use type Dasyure_Local_Delivery.Journal_Recovery_Status;
   use type Dasyure_Local_Delivery.Entry_Key_Lookup_Status;
   use type Dasyure_Delete_Evidence.Evidence_State;
   use type Dasyure_Delete_Evidence_Helpers.Delete_Action;
   use type Dasyure_Delete_Evidence_Helpers.Upsert_Action;
   use type Ada.Calendar.Time;
   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_Groups.Federation.Embedded_Group_Result;
   use type Dasyure_Inbound_Disposition_Helpers.Decision_Reason;
   use type Dasyure_Local_Delivery_Emission_Helpers.Authored_Mutation_Action;
   use type Dasyure_Follow_Maturity_Helpers.Maturity_Decision;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   Max_Conversation_Levels : constant Natural := 48;
   Public_Address : String renames Dasyure_Addressing.Public_Address;
   Heavy_Black_Heart_UTF8 : constant String :=
     Character'Val (16#E2#)
     & Character'Val (16#9D#)
     & Character'Val (16#A4#);
   Black_Heart_Suit_UTF8 : constant String :=
     Character'Val (16#E2#)
     & Character'Val (16#99#)
     & Character'Val (16#A5#);
   Last_Tid_Micros : Long_Long_Integer := -1;

   function Zero_Pad
     (Value : Long_Long_Integer;
      Width : Positive) return String
   is
   begin
      return Dasyure_Number_Format_Helpers.Zero_Pad (Value, Width);
   end Zero_Pad;

   function Read_File (Path : String) return String
     renames Dasyure_Queue_Common.Read_File;

   function String_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "") return String
     renames Dasyure_Queue_Common.String_Field;

   function Natural_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : Natural := 0) return Natural
     renames Dasyure_Queue_Common.Natural_Field;

   function Object_Field
     (Object : Dasyure_JSON.Value;
      Name   : String) return Dasyure_JSON.Value
     renames Dasyure_Queue_Common.Object_Field;

   function JSON_Debug
     (Value : Dasyure_JSON.Value;
      Max   : Natural := 512) return String
     renames Dasyure_Queue_Common.JSON_Debug;

   function User_Config
     (User : Dasyure_Storage.User) return Dasyure_JSON.Value;

   function Verify_Links
     (User : Dasyure_Storage.User) return Boolean
   is
   begin
      return Dasyure_Queue_Webmention.Verify_Links (User);
   end Verify_Links;

   function User_Config
     (User : Dasyure_Storage.User) return Dasyure_JSON.Value
   is
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
   begin
      return Dasyure_JSON.Read (Read_File (Path));
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "queue.user-config",
            Event   => "read-failed",
            Reason  => "user-config-read-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 875,
            Extra   =>
              Dasyure_Log.Field ("action", "read-user-config")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("path", Path)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_JSON.Create_Null;
   end User_Config;

   function Boolean_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : Boolean := False) return Boolean
     renames Dasyure_Queue_Common.Boolean_Field;

   function Parse_ISO_UTC (Value : String) return Ada.Calendar.Time
     renames Dasyure_Queue_Common.Parse_ISO_UTC;

   function ISO_UTC_Now return String
     renames Dasyure_Queue_Common.ISO_UTC_Now;

   function ISO_UTC_At (Date : Ada.Calendar.Time) return String
     renames Dasyure_Queue_Common.ISO_UTC_At;

   function Tid return String is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      Elapsed : constant Duration := Ada.Calendar.Clock - Epoch;
      Whole : Long_Long_Integer := Long_Long_Integer (Elapsed);
      Micros : Long_Long_Integer;
      Fraction : Duration;
      Fraction_Micros : Long_Long_Integer;
      Seconds : Long_Long_Integer;
      Usecs : Long_Long_Integer;
   begin
      if Duration (Whole) > Elapsed then
         Whole := Whole - 1;
      end if;

      Fraction := Elapsed - Duration (Whole);
      Fraction_Micros := Long_Long_Integer (Fraction * 1_000_000.0);

      if Duration (Fraction_Micros) / 1_000_000.0 > Fraction then
         Fraction_Micros := Fraction_Micros - 1;
      end if;

      Micros := Whole * 1_000_000 + Fraction_Micros;

      if Micros <= Last_Tid_Micros then
         Micros := Last_Tid_Micros + 1;
      end if;

      Last_Tid_Micros := Micros;
      Seconds := Micros / 1_000_000;
      Usecs := Micros mod 1_000_000;

      return Zero_Pad (Seconds, 10) & "." & Zero_Pad (Usecs, 6);
   end Tid;

   function Copy_JSON
     (Value : Dasyure_JSON.Value) return Dasyure_JSON.Value
     renames Dasyure_Queue_Common.Copy_JSON;

   function Msg_Base
     (User      : Dasyure_Storage.User;
      Type_Name : String;
      ID_Mode   : String;
      Actor     : String;
      Date_Mode : String;
      Object    : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Msg : Dasyure_JSON.Value := Create_Object;
      ID  : Unbounded_String := Null_Unbounded_String;
   begin
      if ID_Mode = "@dummy" then
         ID := To_Unbounded_String
           (To_String (User.Actor) & "/d/" & Tid & "/" & Type_Name);
      elsif ID_Mode = "@object" then
         declare
            Obj_ID : constant String :=
              (if Dasyure_JSON.Kind (Object) = Dasyure_JSON.String_Value
               then String'(Dasyure_JSON.Get (Object))
               elsif Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
               then String_Field (Object, "id")
               else "");
         begin
            if Obj_ID /= "" then
               ID := To_Unbounded_String
                 (Obj_ID & "/" & Type_Name & "_" & Tid);
            end if;
         end;
      elsif ID_Mode = "@wrapper"
        and then Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
      then
         declare
            Obj_ID : constant String := String_Field (Object, "id");
         begin
            if Obj_ID /= "" then
               ID := To_Unbounded_String (Obj_ID & "/" & Type_Name);
            end if;
         end;
      elsif ID_Mode /= "" then
         ID := To_Unbounded_String (ID_Mode);
      end if;

      Msg := Dasyure_JSON.With_Field (Msg, "@context", Dasyure_JSON.Create
        ("https://www.w3.org/ns/activitystreams"));
      Dasyure_JSON.Set_Field (Msg, "type", Type_Name);

      if To_String (ID) /= "" then
         Dasyure_JSON.Set_Field (Msg, "id", To_String (ID));
      end if;

      if Actor /= "" then
         Dasyure_JSON.Set_Field (Msg, "actor", Actor);
      end if;

      if Date_Mode = "@now" then
         Dasyure_JSON.Set_Field (Msg, "published", ISO_UTC_Now);
      elsif ID_Mode = "@wrapper"
        and then Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
      then
         declare
            Obj_Published : constant String :=
              String_Field (Object, "published");
         begin
            if Obj_Published /= "" then
               Dasyure_JSON.Set_Field (Msg, "published", Obj_Published);
            end if;
         end;
      elsif Date_Mode /= "" then
         Dasyure_JSON.Set_Field (Msg, "published", Date_Mode);
      end if;

      if Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Null_Value then
         Dasyure_JSON.Set_Field (Msg, "object", Object);
      end if;

      return Msg;
   end Msg_Base;

   function Object_Target (Value : Dasyure_JSON.Value) return String;
   function Object_Type (Value : Dasyure_JSON.Value) return String;
   function In_Reply_To (Value : Dasyure_JSON.Value) return String;
   function Attributed_To (Value : Dasyure_JSON.Value) return String;
   function Value_Contains
     (Value  : Dasyure_JSON.Value;
      Needle : String) return Boolean;
   function Is_Public (Message : Dasyure_JSON.Value) return Boolean
     renames Dasyure_Addressing.Is_Public;
   function Is_Public_To (Message : Dasyure_JSON.Value) return Boolean
     renames Dasyure_Addressing.Is_Public_To;

   function Inbound_Audience
     (Message : Dasyure_JSON.Value;
      Object  : Dasyure_JSON.Value;
      Actor   : String)
      return Dasyure_Inbound_Disposition_Helpers.Audience_Class;
   function Is_Message_Mine
     (User  : Dasyure_Storage.User;
      Value : String) return Boolean;
   function Following_List
     (User : Dasyure_Storage.User) return Dasyure_JSON.Value;
   procedure Add_Unique
     (List  : in out String_Vectors.Vector;
      Value : String);
   function String_Array
     (Values : String_Vectors.Vector) return Dasyure_JSON.Value;
   function Timeline_Request
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String;
      Level  : Natural := 0) return Integer;

   function Msg_Accept
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value;
      To     : String) return Dasyure_JSON.Value
   is
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User, "Accept", "@dummy", To_String (User.Actor), "", Object);
   begin
      Dasyure_JSON.Set_Field (Msg, "to", To);
      return Msg;
   end Msg_Accept;

   --  A Reject of the follow they sent us.  Their original Follow is not
   --  kept -- only the fact of it -- so the object is rebuilt from the
   --  two things that identify it: who asked, and who was asked.
   function Msg_Reject_Follow
     (User  : Dasyure_Storage.User;
      Actor : String) return Dasyure_JSON.Value
   is
      Follow : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
      Msg    : Dasyure_JSON.Value;
   begin
      Dasyure_JSON.Set_Field (Follow, "type", String'("Follow"));
      Dasyure_JSON.Set_Field (Follow, "actor", Actor);
      Dasyure_JSON.Set_Field (Follow, "object", To_String (User.Actor));
      Msg :=
        Msg_Base
          (User, "Reject", "@dummy", To_String (User.Actor), "", Follow);
      Dasyure_JSON.Set_Field (Msg, "to", Actor);
      return Msg;
   end Msg_Reject_Follow;

   function Msg_Follow
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String) return Dasyure_JSON.Value
   is
      Actor_Object : Dasyure_JSON.Value;
      Actor_URL : Unbounded_String := Null_Unbounded_String;
      WF_Actor  : Dasyure_Storage.Text;
      WF_UID    : Dasyure_Storage.Text;
      Status    : Integer;
      Real_Actor : Unbounded_String := Null_Unbounded_String;
   begin
      if Starts_With (Actor, "https://")
        or else Starts_With (Actor, "http://")
      then
         Actor_URL := To_Unbounded_String (Actor);
      else
         Status := Dasyure_S2S_HTTP.Webfinger_Request_Signed
           (Config, User, Actor, WF_Actor, WF_UID);

         if Status >= 200 and then Status <= 299 then
            Actor_URL := WF_Actor;
         end if;
      end if;

      if To_String (Actor_URL) = "" then
         return Dasyure_JSON.Create_Null;
      end if;

      Status := Dasyure_S2S_HTTP.Actor_Request
        (Config, User, To_String (Actor_URL), Actor_Object);

      if Status >= 200 and then Status <= 299 then
         Real_Actor := To_Unbounded_String
           (String_Field (Actor_Object, "id", To_String (Actor_URL)));
      end if;

      if To_String (Real_Actor) = "" then
         return Dasyure_JSON.Create_Null;
      end if;

      return Msg_Base
        (User,
         "Follow",
         "@dummy",
         To_String (User.Actor),
         "",
         Dasyure_JSON.Create (To_String (Real_Actor)));
   end Msg_Follow;

   function Msg_Follow_Known_Actor
     (User  : Dasyure_Storage.User;
      Actor : String) return Dasyure_JSON.Value
   is
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Follow",
           "@dummy",
           To_String (User.Actor),
           "",
           Dasyure_JSON.Create (Actor));
   begin
      if Actor = "" then
         return Dasyure_JSON.Create_Null;
      end if;

      Dasyure_JSON.Set_Field (Msg, "to", Actor);
      return Msg;
   end Msg_Follow_Known_Actor;

   function Msg_Undo
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Undo",
           "@object",
           To_String (User.Actor),
           "@now",
           Object);
   begin
      if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value then
         declare
            Target : constant String := Object_Target (Object);
         begin
            if Target /= "" then
               Dasyure_JSON.Set_Field (Msg, "to", Target);
            end if;
         end;
      end if;

      return Msg;
   end Msg_Undo;

   function Msg_Pong
     (User   : Dasyure_Storage.User;
      To     : String;
      Object : String) return Dasyure_JSON.Value
   is
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Pong",
           "@dummy",
           To_String (User.Actor),
           "",
           Dasyure_JSON.Create (Object));
   begin
      Dasyure_JSON.Set_Field (Msg, "to", To);
      return Msg;
   end Msg_Pong;

   function Msg_Ping
     (User : Dasyure_Storage.User;
      To   : String) return Dasyure_JSON.Value
   is
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Ping",
           "@dummy",
           To_String (User.Actor),
           "",
           Dasyure_JSON.Create_Null);
   begin
      Dasyure_JSON.Set_Field (Msg, "to", To);
      return Msg;
   end Msg_Ping;

   function Msg_Move
     (User        : Dasyure_Storage.User;
      New_Account : String) return Dasyure_JSON.Value
   is
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Move",
           "@dummy",
           To_String (User.Actor),
           "",
           Dasyure_JSON.Create (To_String (User.Actor)));
   begin
      Dasyure_JSON.Set_Field (Msg, "target", New_Account);
      return Msg;
   end Msg_Move;

   function Msg_Create
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Create",
           "@wrapper",
           To_String (User.Actor),
           "",
           Object);
      Atto : constant String := Attributed_To (Object);
   begin
      if Atto /= "" then
         Dasyure_JSON.Set_Field (Msg, "attributedTo", Atto);
      end if;

      if Dasyure_JSON.Kind (Object_Field (Object, "cc")) /= Dasyure_JSON.Null_Value then
         Dasyure_JSON.Set_Field (Msg, "cc", Object_Field (Object, "cc"));
      end if;

      if Dasyure_JSON.Kind (Object_Field (Object, "to")) /= Dasyure_JSON.Null_Value then
         Dasyure_JSON.Set_Field (Msg, "to", Object_Field (Object, "to"));
      else
         Dasyure_JSON.Set_Field (Msg, "to", Public_Address);
      end if;

      if Dasyure_JSON.Kind (Object_Field (Object, "audience")) /=
        Dasyure_JSON.Null_Value
      then
         Dasyure_JSON.Set_Field (Msg, "audience", Object_Field (Object, "audience"));
      end if;

      return Msg;
   end Msg_Create;

   function Publish_User_Projection
     (Config           : Dasyure_Server_Config.Server_Config;
      Target_User      : Dasyure_Storage.User;
      Timeline         : Dasyure_Local_Delivery.Timeline_Kind;
      Entry_ID         : String;
      Object_ID_Value  : String;
      Projection       : Dasyure_JSON.Value;
      Projection_Type  : Dasyure_Local_Delivery.Projection_Kind;
      Parent_Job_ID    : String;
      Parent_Order_Key : String) return Boolean;

   function Report_To_Admin
     (Config           : Dasyure_Server_Config.Server_Config;
      Sender           : Dasyure_Storage.User;
      Text             : String;
      Parent_Job_ID    : String := "";
      Parent_Order_Key : String := "") return Boolean
   is
      use Dasyure_JSON;
      Admin : Dasyure_Storage.User;
   begin
      if To_String (Config.Admin_Account) = ""
        or else not Dasyure_Storage.Open_User
          (Config, To_String (Config.Admin_Account), Admin)
      then
         Dasyure_Log.Debug_XULF
           (Context => "queue.report",
            Event   => "no-admin",
            Reason  => "admin-account-not-configured",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 1276,
            Site    => "xulf-6a1b2c3d-8e4f-4a5b-9c6d-7e8f9a0b1c2d",
            Extra   => Dasyure_Log.Field ("uid", To_String (Sender.UID)),
            Required_Fields => "uid");
         return False;
      end if;

      declare
         Allocated_Key : Dasyure_Spool_Helpers.V2_Queue_ID_String;
         Key_Reserved  : Boolean := False;
         Order_Key     : Unbounded_String :=
           To_Unbounded_String (Parent_Order_Key);
      begin
         if Parent_Order_Key = "" and then Parent_Job_ID = "" then
            Dasyure_Durable_Spool.V2.Reserve_Order_Key
              (Allocated_Key, Key_Reserved);
            if Key_Reserved then
               Order_Key := To_Unbounded_String (Allocated_Key);
            end if;
         elsif Parent_Job_ID /= ""
           and then Dasyure_Local_Delivery_Helpers.Valid_Order_Key
             (Parent_Order_Key)
         then
            Key_Reserved := True;
         end if;

         if not Key_Reserved then
            return False;
         end if;

         declare
            Key : constant String := To_String (Order_Key);
            ID  : constant String :=
              To_String (Sender.Actor) & "/report/" & Key;
            Effective_Parent_ID : constant String :=
              (if Parent_Job_ID /= "" then Parent_Job_ID else ID);
            To_List : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
            CC_List : constant Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
            Note : Dasyure_JSON.Value :=
              Msg_Base (Sender, "Note", ID, "", "@now", Dasyure_JSON.Create_Null);
            Status_Projection : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            Notification : Dasyure_JSON.Value := Create_Object;
         begin
            Append (To_List, Create (To_String (Admin.Actor)));
            Dasyure_JSON.Set_Field (Note, "attributedTo", To_String (Sender.Actor));
            Dasyure_JSON.Set_Field (Note, "content", Text);
            Dasyure_JSON.Set_Field (Note, "sourceContent", Text);
            Dasyure_JSON.Set_Field (Note, "to", To_List);
            Dasyure_JSON.Set_Field (Note, "cc", CC_List);
            Dasyure_JSON.Set_Field (Note, "url", ID);

         -- Written directly into the admin's own storage rather than
         -- routed through Enqueue_Message/the shared-inbox self-post
         -- round-trip that normal local delivery uses: that path's
         -- anti-echo guard (Is_Message_For_User rejects any message whose
         -- "actor" equals the recipient) would silently drop this note
         -- whenever the admin account is also the Sender (the S2S inbound
         -- Flag case, where there is no other legitimate local sender
         -- identity to sign as) -- confirmed live against a real
         -- GoToSocial-filed report, see TODO.md.
            if not Dasyure_Storage.Add_Object (Config, ID, Note) then
               return False;
            end if;

            Status_Projection := Dasyure_Status_Projection.Build_Local
              (Config, Sender, Note);
            if Dasyure_JSON.Kind (Status_Projection) /= Dasyure_JSON.Object_Value
              or else not Publish_User_Projection
                (Config, Admin, Dasyure_Local_Delivery.Home_Timeline,
                 ID, ID, Status_Projection,
                 Dasyure_Local_Delivery.Status_Projection,
                 Effective_Parent_ID, Key)
            then
               return False;
            end if;

            Dasyure_JSON.Set_Field (Notification, "id", Key);
            Notification := Dasyure_JSON.With_Field (Notification, "type", Dasyure_JSON.Create
              ("mention"));
            Dasyure_JSON.Set_Field (Notification, "created_at", ISO_UTC_Now);
            Dasyure_JSON.Set_Field (Notification, "account", Object_Field (Status_Projection,
              "account"));
            Dasyure_JSON.Set_Field (Notification, "status", Status_Projection);
            if not Publish_User_Projection
              (Config, Admin, Dasyure_Local_Delivery.Notifications_Timeline,
               ID & "/notification", ID, Notification,
               Dasyure_Local_Delivery.Notification_Projection,
               Effective_Parent_ID, Key)
            then
               return False;
            end if;

         -- The notification projection above is the admin's whole
         -- notice: no external channel is left to forward it to.
            return True;
         end;
      end;
   end Report_To_Admin;

   function Notify_Webmention
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Source : String;
      Target : String) return Boolean
   is
      use Dasyure_JSON;
      Identity : constant String :=
        To_String (User.Actor)
        & "/webmention/"
        & GNAT.MD5.Digest (Source & ASCII.NUL & Target);
      Candidate : Dasyure_Spool_Helpers.V2_Queue_ID_String;
      Candidate_Reserved : Boolean := False;
      Projection : Dasyure_JSON.Value := Create_Object;
      Account : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;

      function Notification_Date (Key : String) return String is
         Epoch : constant Ada.Calendar.Time :=
           Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      begin
         return ISO_UTC_At
           (Epoch
            + Duration
              (Dasyure_Spool_Helpers.Parse_V2_Queue_ID (Key).Timestamp_Us)
              / 1_000_000.0);
      exception
         when others =>
            return "1970-01-01T00:00:00Z";
      end Notification_Date;
   begin
      if Source = "" or else Target = "" then
         return False;
      end if;

      Dasyure_Durable_Spool.V2.Reserve_Order_Key
        (Candidate, Candidate_Reserved);
      if not Candidate_Reserved then
         return False;
      end if;

      Account := Dasyure_Status_Projection.Build_Remote_Account
        (Config, Source);
      if Dasyure_JSON.Kind (Account) /= Dasyure_JSON.Object_Value then
         return False;
      end if;

      --  `mention` is understood by Mastodon clients.  The extension fields
      --  retain the more precise Webmention semantics and original IRIs.
      Dasyure_JSON.Set_Field (Projection, "id", Candidate);
      Projection := Dasyure_JSON.With_Field (Projection, "type", Dasyure_JSON.Create ("mention"));
      Dasyure_JSON.Set_Field (Projection, "created_at", Notification_Date (Candidate));
      Dasyure_JSON.Set_Field (Projection, "account", Account);
      Projection := Dasyure_JSON.With_Field (Projection, "instance_type", Dasyure_JSON.Create
        ("Webmention"));
      Dasyure_JSON.Set_Field (Projection, "instance_source", Source);
      Dasyure_JSON.Set_Field (Projection, "instance_target", Target);

      return Dasyure_Queue_Publisher.Publish_Local_Delivery
        (Base            => To_String (Config.Basedir),
         UID             => To_String (User.UID),
         Parent_Job_ID   => Identity,
         Timeline        => Dasyure_Local_Delivery.Notifications_Timeline,
         Operation       => Dasyure_Local_Delivery.Upsert_Operation,
         Entry_Key       => Candidate,
         Mutation_Key    => Candidate,
         Entry_ID        => Identity,
         Object_ID       => Identity,
         Revision        => Dasyure_Status_Projection.Revision (Projection),
         Projection_Type => Dasyure_Local_Delivery.Notification_Projection,
         Projection      => Projection);
   exception
      when others =>
         return False;
   end Notify_Webmention;

   function Notify_Follow_Repaired
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String;
      Why    : String) return Boolean
   is
      use Dasyure_JSON;
      Identity : constant String :=
        To_String (User.Actor) & "/graph-repair/" & GNAT.MD5.Digest (Actor);
      Candidate : Dasyure_Spool_Helpers.V2_Queue_ID_String;
      Candidate_Reserved : Boolean := False;
      Projection : Dasyure_JSON.Value := Create_Object;
      Account : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
   begin
      Dasyure_Durable_Spool.V2.Reserve_Order_Key
        (Candidate, Candidate_Reserved);
      if not Candidate_Reserved then
         return False;
      end if;
      Account := Dasyure_Status_Projection.Build_Remote_Account
        (Config, Actor);
      if Dasyure_JSON.Kind (Account) /= Dasyure_JSON.Object_Value then
         return False;
      end if;
      --  Not a type Mastodon clients know, so they leave it out; the web
      --  UI names it.
      Dasyure_JSON.Set_Field (Projection, "id", Candidate);
      Projection := Dasyure_JSON.With_Field
        (Projection, "type", Dasyure_JSON.Create ("follow_repaired"));
      Dasyure_JSON.Set_Field (Projection, "created_at", ISO_UTC_Now);
      Dasyure_JSON.Set_Field (Projection, "account", Account);
      Dasyure_JSON.Set_Field (Projection, "instance_reason", Why);
      return Dasyure_Queue_Publisher.Publish_Local_Delivery
        (Base            => To_String (Config.Basedir),
         UID             => To_String (User.UID),
         Parent_Job_ID   => Identity,
         Timeline        => Dasyure_Local_Delivery.Notifications_Timeline,
         Operation       => Dasyure_Local_Delivery.Upsert_Operation,
         Entry_Key       => Candidate,
         Mutation_Key    => Candidate,
         Entry_ID        => Identity,
         Object_ID       => Identity,
         Revision        => Dasyure_Status_Projection.Revision (Projection),
         Projection_Type => Dasyure_Local_Delivery.Notification_Projection,
         Projection      => Projection);
   exception
      when others =>
         return False;
   end Notify_Follow_Repaired;

   function Msg_Featured
     (User      : Dasyure_Storage.User;
      Type_Name : String;
      ID        : String) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User, Type_Name, "@dummy", To_String (User.Actor), "@now",
           Create (ID));
      CC_List : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
   begin
      Append (CC_List, Create (To_String (User.Actor) & "/followers"));
      Dasyure_JSON.Set_Field (Msg, "target", To_String (User.Actor) & "/featured");
      Dasyure_JSON.Set_Field (Msg, "to", Public_Address);
      Dasyure_JSON.Set_Field (Msg, "cc", CC_List);
      return Msg;
   end Msg_Featured;

   function Pin_Featured
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      pragma Unreferenced (Config);
   begin
      return Dasyure_Storage.Enqueue_Message
        (User, Msg_Featured (User, "Add", ID));
   end Pin_Featured;

   function Unpin_Featured
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      pragma Unreferenced (Config);
   begin
      return Dasyure_Storage.Enqueue_Message
        (User, Msg_Featured (User, "Remove", ID));
   end Unpin_Featured;

   function Msg_Replies
     (User : Dasyure_Storage.User;
      ID   : String) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      R_ID : constant String :=
        To_String (User.Actor) & "/r/" &
        ID (ID'First + To_String (User.Actor)'Length + 3 .. ID'Last);
      Result : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "CollectionPage",
           R_ID & "?page=true",
           "",
           "",
           Dasyure_JSON.Create_Null);
      Items : constant Dasyure_JSON.Value := Create_Array;
   begin
      Dasyure_JSON.Unset_Field (Result, "@context");
      Dasyure_JSON.Unset_Field (Result, "id");
      Dasyure_JSON.Set_Field (Result, "partOf", R_ID);
      Dasyure_JSON.Set_Field (Result, "next", R_ID & "?page=true");
      Dasyure_JSON.Set_Field (Result, "items", Items);
      return Result;
   end Msg_Replies;

   procedure Append_Unique_JSON
     (List  : in out Dasyure_JSON.Value;
      Value : String)
   is
      use Dasyure_JSON;
   begin
      if Value /= "" and then not Value_Contains (List, Value) then
         Append (List, Create (Value));
      end if;
   end Append_Unique_JSON;

   function HTML_Entity_End (Value : String; Pos : Positive) return Natural is
      Last : Natural := Pos + 2;
   begin
      if Pos + 3 > Value'Last
        or else Value (Pos) /= '&'
        or else Value (Pos + 1) /= '#'
        or else not (Value (Pos + 2) in '0' .. '9')
      then
         return 0;
      end if;

      while Last <= Value'Last and then Value (Last) in '0' .. '9' loop
         Last := Last + 1;
      end loop;

      if Last <= Value'Last and then Value (Last) = ';' then
         return Last;
      end if;

      return 0;
   end HTML_Entity_End;

   function Hostname_From_URL (URL : String) return String is
   begin
      return Dasyure_URL_Helpers.Hostname_From_URL (URL);
   end Hostname_From_URL;

   function Mention_Default_Server
     (Config : Dasyure_Server_Config.Server_Config;
      Tags   : Dasyure_JSON.Value) return String
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Tags) = Dasyure_JSON.Array_Value then
         declare
            Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Tags);
         begin
            for Index in 1 .. Length (Arr) loop
               declare
                  Item : constant Dasyure_JSON.Value := Get (Arr, Index);
                  Name : constant String := String_Field (Item, "name");
                  At_Pos : Natural := 0;
               begin
                  if Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                    and then String_Field (Item, "type") = "Mention"
                    and then Name /= ""
                  then
                     for Pos in reverse Name'Range loop
                        if Name (Pos) = '@' then
                           At_Pos := Pos;
                           exit;
                        end if;
                     end loop;

                     if At_Pos /= 0 and then At_Pos < Name'Last then
                        return Name (At_Pos + 1 .. Name'Last);
                     end if;
                  end if;
               end;
            end loop;
         end;
      end if;

      return To_String (Config.Host);
   end Mention_Default_Server;

   procedure Append_Mention_Tag
     (Tags  : in out Dasyure_JSON.Value;
      Href  : String;
      Name  : String)
   is
      use Dasyure_JSON;
      Tag : Dasyure_JSON.Value := Create_Object;
   begin
      if Href = "" or else Name = "" then
         return;
      end if;

      --  Once each: a reply tags the author it answers, who is often
      --  named in its text too.  Another name of the same actor stays,
      --  because mentions are linked by the name they are written with.
      for Index in 1 .. Length (Tags) loop
         if String_Field (Get (Tags, Index), "type") = "Mention"
           and then String_Field (Get (Tags, Index), "href") = Href
           and then String_Field (Get (Tags, Index), "name") = Name
         then
            return;
         end if;
      end loop;

      Tag := Dasyure_JSON.With_Field (Tag, "type", Dasyure_JSON.Create ("Mention"));
      Dasyure_JSON.Set_Field (Tag, "href", Href);
      Dasyure_JSON.Set_Field (Tag, "name", Name);
      Append (Tags, Tag);
   end Append_Mention_Tag;

   procedure Add_Reply_Mention_Tag
     (Config : Dasyure_Server_Config.Server_Config;
      Actor  : String;
      Tags   : in out Dasyure_JSON.Value)
   is
      Actor_Object : Dasyure_JSON.Value;
   begin
      if Actor = "" then
         return;
      end if;

      if Dasyure_Storage.Get_Object (Config, Actor, Actor_Object) then
         declare
            Username : constant String :=
              String_Field (Actor_Object, "preferredUsername");
            Host     : constant String := Hostname_From_URL (Actor);
         begin
            if Username /= "" and then Host /= "" then
               Append_Mention_Tag
                 (Tags, Actor, "@" & Username & "@" & Host);
            end if;
         end;
      end if;
   end Add_Reply_Mention_Tag;

   function Markdown_Strip_Line (Value : String) return String is
   begin
      return Ada.Strings.Fixed.Trim (Value, Ada.Strings.Both);
   end Markdown_Strip_Line;

   function Media_Type (URL : String) return String;

   function Is_Local_URL
     (Config : Dasyure_Server_Config.Server_Config;
      Value  : String) return Boolean;

   function HTML_Encode (Value : String) return String is
   begin
      return Dasyure_Escaping_Helpers.HTML_Encode (Value);
   end HTML_Encode;

   function Protect_Tag_Chars (Value : String) return String is
   begin
      return Dasyure_Escaping_Helpers.Protect_Tag_Chars (Value);
   end Protect_Tag_Chars;

   function Format_Markdown_Link (Value : String) return String is
   begin
      return Dasyure_Escaping_Helpers.Format_Markdown_Link (Value);
   end Format_Markdown_Link;

   function Attachment_Contains
     (List : Dasyure_JSON.Value;
      URL  : String) return Boolean
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (List) /= Dasyure_JSON.Array_Value then
         return False;
      end if;

      declare
         Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (List);
      begin
         for Index in 1 .. Length (Arr) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Arr, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                 and then String_Field (Item, "url") = URL
               then
                  return True;
               end if;
            end;
         end loop;
      end;

      return False;
   end Attachment_Contains;

   procedure Add_Attachment
     (List : in out Dasyure_JSON.Value;
      URL  : String;
      Name : String)
   is
      use Dasyure_JSON;
      Mime : constant String := Media_Type (URL);
      Item : Dasyure_JSON.Value := Create_Object;
   begin
      if URL = "" or else Attachment_Contains (List, URL) then
         return;
      end if;

      Dasyure_JSON.Set_Field (Item, "mediaType", Mime);
      Dasyure_JSON.Set_Field (Item, "url", URL);
      Dasyure_JSON.Set_Field (Item, "name", Name);
      Dasyure_JSON.Set_Field (Item, "type", Dasyure_Content_Type_Helpers.AS2_Type_For_Media_Type (
        Mime));
      Append (List, Item);
   end Add_Attachment;

   function Format_Markdown_Image
     (Value       : String;
      Auto_Attach : in out Dasyure_JSON.Value) return String
   is
      Sep : constant Natural := Ada.Strings.Fixed.Index (Value, "](");
   begin
      if Sep = 0
        or else Value'Length < 5
        or else Value (Value'First) /= '!'
        or else Value (Value'First + 1) /= '['
        or else Value (Value'Last) /= ')'
      then
         return Value;
      end if;

      declare
         Raw_URL : constant String := Value (Sep + 2 .. Value'Last - 1);
         Alt : constant String :=
           Protect_Tag_Chars (Value (Value'First + 2 .. Sep - 1));
      begin
         -- Only http/https may become an attachment fetch target or a
         -- clickable href -- see Dasyure_Escaping_Helpers.Format_URL.
         if not Dasyure_String_Helpers.Is_HTTP_URL (Raw_URL) then
            return Alt;
         end if;

         declare
            URL : constant String := Protect_Tag_Chars (Raw_URL);
            Mime : constant String := Media_Type (URL);
         begin
            if Starts_With (Mime, "image/") then
               Add_Attachment (Auto_Attach, URL, Alt);
               return "";
            end if;

            return "<a href=""" & URL & """>" & Alt & "</a>";
         end;
      end;
   end Format_Markdown_Image;

   function Format_URL (Value : String) return String is
   begin
      return Dasyure_Escaping_Helpers.Format_URL (Value);
   end Format_URL;

   function Format_Line
     (Value       : String;
      Auto_Attach : in out Dasyure_JSON.Value) return String
   is
      Result : Unbounded_String;
      Pos    : Positive := Value'First;

      --  Where the last "://" and ")" start, looked up once: searching the
      --  rest of the line again at every character costs the square of its
      --  length.
      Last_Scheme : constant Natural :=
        Ada.Strings.Fixed.Index (Value, "://", Ada.Strings.Backward);
      Last_Paren  : constant Natural :=
        Ada.Strings.Fixed.Index (Value, ")", Ada.Strings.Backward);

      function Find_From (Pattern : String; From : Positive) return Natural is
      begin
         if From > Value'Last then
            return 0;
         end if;

         return Ada.Strings.Fixed.Index (Value (From .. Value'Last), Pattern);
      end Find_From;

      procedure Append_Markup
        (Open_Pos : Positive;
         Close_Pos : Natural;
         Marker_Length : Positive;
         Prefix : String;
         Suffix : String;
         Encode : Boolean := False)
      is
         Inner_First : constant Natural := Open_Pos + Marker_Length;
         Inner_Last  : constant Natural := Close_Pos - 1;
         Inner       : constant String :=
           (if Inner_Last >= Inner_First
            then Value (Inner_First .. Inner_Last)
            else "");
      begin
         Append (Result, Prefix);
         Append (Result, (if Encode then HTML_Encode (Inner) else Inner));
         Append (Result, Suffix);
         Pos := Close_Pos + Marker_Length;
      end Append_Markup;
   begin
      if Value = "" then
         return "";
      end if;

      while Pos <= Value'Last loop
         if Value (Pos) = '`' then
            declare
               Close_Pos : constant Natural := Find_From ("`", Pos + 1);
            begin
               if Close_Pos /= 0 then
                  Append_Markup (Pos, Close_Pos, 1, "<code>", "</code>", True);
               else
                  Append (Result, Value (Pos));
                  Pos := Pos + 1;
               end if;
            end;
         elsif Pos + 2 <= Value'Last
           and then Value (Pos .. Pos + 2) = "***"
         then
            declare
               Close_Pos : constant Natural := Find_From ("***", Pos + 3);
            begin
               if Close_Pos /= 0 then
                  Append_Markup
                    (Pos, Close_Pos, 3, "<b><i>", "</i></b>");
               else
                  Append (Result, Value (Pos));
                  Pos := Pos + 1;
               end if;
            end;
         elsif Pos + 1 <= Value'Last
           and then Value (Pos .. Pos + 1) = "**"
         then
            declare
               Close_Pos : constant Natural := Find_From ("**", Pos + 2);
            begin
               if Close_Pos /= 0 then
                  Append_Markup (Pos, Close_Pos, 2, "<b>", "</b>");
               else
                  Append (Result, Value (Pos));
                  Pos := Pos + 1;
               end if;
            end;
         elsif Value (Pos) = '*' then
            declare
               Close_Pos : constant Natural := Find_From ("*", Pos + 1);
            begin
               if Close_Pos /= 0 then
                  Append_Markup (Pos, Close_Pos, 1, "<i>", "</i>");
               else
                  Append (Result, Value (Pos));
                  Pos := Pos + 1;
               end if;
            end;
         elsif Pos + 1 <= Value'Last
           and then Value (Pos .. Pos + 1) = "__"
         then
            declare
               Close_Pos : constant Natural := Find_From ("__", Pos + 2);
            begin
               if Close_Pos /= 0 then
                  Append_Markup (Pos, Close_Pos, 2, "<u>", "</u>");
               else
                  Append (Result, Value (Pos));
                  Pos := Pos + 1;
               end if;
            end;
         elsif Pos + 1 <= Value'Last
           and then Value (Pos .. Pos + 1) = "~~"
         then
            declare
               Close_Pos : constant Natural := Find_From ("~~", Pos + 2);
            begin
               if Close_Pos /= 0 then
                  Append_Markup (Pos, Close_Pos, 2, "<s>", "</s>", True);
               else
                  Append (Result, Value (Pos));
                  Pos := Pos + 1;
               end if;
            end;
         elsif Pos + 1 <= Value'Last
           and then Value (Pos) = '!'
           and then Value (Pos + 1) = '['
         then
            declare
               Close_Pos : constant Natural :=
                 (if Last_Paren < Pos + 2 then 0
                  else Find_From (")", Pos + 2));
            begin
               if Close_Pos /= 0 then
                  Append
                    (Result,
                     Format_Markdown_Image
                       (Value (Pos .. Close_Pos), Auto_Attach));
                  Pos := Close_Pos + 1;
               else
                  Append (Result, Value (Pos));
                  Pos := Pos + 1;
               end if;
            end;
         elsif Value (Pos) = '[' then
            declare
               Close_Pos : constant Natural :=
                 (if Last_Paren < Pos + 1 then 0
                  else Find_From (")", Pos + 1));
            begin
               if Close_Pos /= 0 then
                  Append
                    (Result,
                     Format_Markdown_Link (Value (Pos .. Close_Pos)));
                  Pos := Close_Pos + 1;
               else
                  Append (Result, Value (Pos));
                  Pos := Pos + 1;
               end if;
            end;
         elsif Value (Pos) in 'a' .. 'z' and then Pos <= Last_Scheme
         then
            declare
               Last : Natural := Pos;
            begin
               while Last <= Value'Last
                 and then Value (Last) /= ' '
                 and then Value (Last) /= ASCII.HT
               loop
                  Last := Last + 1;
               end loop;

               declare
                  Token : constant String := Value (Pos .. Last - 1);
               begin
                  if Ada.Strings.Fixed.Index (Token, "://") /= 0 then
                     Append (Result, Format_URL (Token));
                  else
                     Append (Result, Token);
                  end if;
               end;

               Pos := Last;
            end;
         else
            Append (Result, Value (Pos));
            Pos := Pos + 1;
         end if;
      end loop;

      return To_String (Result);
   end Format_Line;

   function Markdown_Content
     (Value       : String;
      Auto_Attach : in out Dasyure_JSON.Value) return String
   is
      Result : Unbounded_String;
      Pos    : Positive := Value'First;
      In_Pre : Boolean := False;
      In_Blq : Boolean := False;
      In_UL  : Boolean := False;

      procedure Close_Blocks is
      begin
         if In_Blq then
            Append (Result, "</blockquote>");
            In_Blq := False;
         end if;

         if In_UL then
            Append (Result, "</ul>");
            In_UL := False;
         end if;
      end Close_Blocks;

      procedure Process_Line (Line : String) is
         S : constant String := Markdown_Strip_Line (Line);
         F : constant String := Format_Line (S, Auto_Attach);
      begin
         if S = "```" then
            if not In_Pre then
               Close_Blocks;
               Append (Result, "<pre>");
            else
               Append (Result, "</pre>");
            end if;

            In_Pre := not In_Pre;
            return;
         end if;

         if In_Pre then
            Append (Result, S);
            Append (Result, "<br>");
            return;
         end if;

         if Starts_With (S, "---") then
            Close_Blocks;
            Append (Result, "<hr>");
            if S'Length > 3 then
               Append
                 (Result,
                  Format_Line
                    (Markdown_Strip_Line (S (S'First + 3 .. S'Last)),
                     Auto_Attach));
            end if;
            return;
         elsif Starts_With (S, "# ") then
            Close_Blocks;
            Append (Result, "<h2>");
            Append
              (Result,
               Format_Line
                 (Markdown_Strip_Line (S (S'First + 2 .. S'Last)),
                  Auto_Attach));
            Append (Result, "</h2>");
            return;
         elsif Starts_With (S, "## ") then
            Close_Blocks;
            Append (Result, "<h2>");
            Append
              (Result,
               Format_Line
                 (Markdown_Strip_Line (S (S'First + 3 .. S'Last)),
                  Auto_Attach));
            Append (Result, "</h2>");
            return;
         elsif Starts_With (S, "### ") then
            Close_Blocks;
            Append (Result, "<h3>");
            Append
              (Result,
               Format_Line
                 (Markdown_Strip_Line (S (S'First + 4 .. S'Last)),
                  Auto_Attach));
            Append (Result, "</h3>");
            return;
         elsif Starts_With (S, ">") then
            if In_UL then
               Append (Result, "</ul>");
               In_UL := False;
            end if;

            if not In_Blq then
               Append (Result, "<blockquote>");
               In_Blq := True;
            end if;

            if S'Length > 1 then
               Append
                 (Result,
                  Format_Line
                    (Markdown_Strip_Line (S (S'First + 1 .. S'Last)),
                     Auto_Attach));
            end if;
            Append (Result, "<br>");
            return;
         elsif Starts_With (S, "* ") or else Starts_With (S, "- ") then
            if In_Blq then
               Append (Result, "</blockquote>");
               In_Blq := False;
            end if;

            if not In_UL then
               Append (Result, "<ul>");
               In_UL := True;
            end if;

            Append (Result, "<li>");
            Append
              (Result,
               Format_Line
                 (Markdown_Strip_Line (S (S'First + 1 .. S'Last)),
                  Auto_Attach));
            return;
         end if;

         Close_Blocks;
         Append (Result, F);
         Append (Result, "<br>");
      end Process_Line;
   begin
      if Value = "" then
         return "";
      end if;

      while Pos <= Value'Last loop
         declare
            Stop : Natural := Pos;
         begin
            while Stop <= Value'Last and then Value (Stop) /= ASCII.LF loop
               Stop := Stop + 1;
            end loop;

            Process_Line (Value (Pos .. Stop - 1));
            exit when Stop > Value'Last;
            Pos := Stop + 1;
         end;
      end loop;

      if In_Blq then
         Append (Result, "</blockquote>");
      end if;

      if In_Pre then
         Append (Result, "</pre>");
      end if;

      if In_UL then
         Append (Result, "</ul>");
      end if;

      return To_String (Result);
   end Markdown_Content;

   function Plain_Text_Content (Value : String) return String is
      Result : Unbounded_String;
   begin
      for Character of Value loop
         case Character is
            when '&' => Append (Result, "&amp;");
            when '<' => Append (Result, "&lt;");
            when '>' => Append (Result, "&gt;");
            when '"' => Append (Result, "&quot;");
            when ASCII.LF => Append (Result, "<br>");
            when ASCII.CR => null;
            when others => Append (Result, Character);
         end case;
      end loop;
      return To_String (Result);
   end Plain_Text_Content;

   --  The formats the composer offers, named once.  The menu in the
   --  browser and the server that has to agree with it are two lists
   --  that nothing forces to match, so everything the server knows
   --  about a format lives here and nowhere else.  A client that says
   --  nothing, or says something unknown, means Markdown.
   function Normalized_Content_Type (Value : String) return String is
      Lower : constant String := Ada.Characters.Handling.To_Lower (Value);
   begin
      if Lower = "text/plain" then
         return "text/plain";
      elsif Lower = "text/html" then
         return "text/html";
      else
         return "text/markdown";
      end if;
   end Normalized_Content_Type;

   --  What each of those three means.  Plain text is escaped, Markdown
   --  is rendered, and HTML is the author's own markup put through the
   --  allowlist the rest of the server already uses -- the same one
   --  that guards a stranger's content, because what goes out from here
   --  is read by strangers.  Input too long for the proved sanitizer
   --  keeps nothing rather than passing unchecked.
   function Formatted_Source
     (Value       : String;
      Media_Type  : String;
      Auto_Attach : in out Dasyure_JSON.Value) return String is
   begin
      if Media_Type = "text/plain" then
         return Plain_Text_Content (Value);
      elsif Media_Type = "text/html" then
         return
           (if Value'Length
              <= Dasyure_Html_Sanitizer_Helpers.Max_Sanitize_Input_Length
            and then Value'Last <= Natural'Last - 4096
            then Dasyure_Html_Sanitizer_Helpers.Sanitize_Content (Value)
            else "");
      else
         return Markdown_Content (Value, Auto_Attach);
      end if;
   end Formatted_Source;

   function Ends_With_SNAC_Block (Value : String) return Boolean is
   begin
      return Ends_With (Value, "<br>")
        or else Ends_With (Value, "</blockquote>")
        or else Ends_With (Value, "</pre>")
        or else Ends_With (Value, "</ul>")
        or else Ends_With (Value, "</h2>")
        or else Ends_With (Value, "</h3>")
        or else Ends_With (Value, "<hr>");
   end Ends_With_SNAC_Block;

   function Note_Content_With_Tags
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Value  : String;
      Tags   : in out Dasyure_JSON.Value) return String
   is
      use Dasyure_JSON;
      Result : Unbounded_String;
      Pos    : Positive := Value'First;
      Def_Srv : constant String := Mention_Default_Server (Config, Tags);
   begin
      if Value = "" then
         return "";
      end if;

      while Pos <= Value'Last loop
         if Value (Pos) = ASCII.LF then
            Append (Result, "<br>");
            Pos := Pos + 1;
         elsif Value (Pos) = '&'
           and then HTML_Entity_End (Value, Pos) /= 0
         then
            declare
               Last : constant Natural := HTML_Entity_End (Value, Pos);
            begin
               Append (Result, Value (Pos .. Last));
               Pos := Last + 1;
            end;
         elsif Value (Pos) = '@'
           and then Pos < Value'Last
           and then Is_Hashtag_Character (Value (Pos + 1))
         then
            declare
               Last     : Natural :=
                 Dasyure_String_Helpers.Mention_User_Last (Value, Pos + 1) + 1;
               Host_Pos : Natural := 0;
            begin
               if Last <= Value'Last
                 and then Value (Last) = '@'
                 and then Last < Value'Last
                 and then Is_Mention_Host_Character (Value (Last + 1))
               then
                  Host_Pos := Last;
                  Last := Last + 1;

                  while Last <= Value'Last
                    and then Is_Mention_Host_Character (Value (Last))
                  loop
                     Last := Last + 1;
                  end loop;

                  --  A port, when the colon is followed by digits; a colon
                  --  that ends a sentence is not part of the host.
                  if Last < Value'Last
                    and then Value (Last) = ':'
                    and then Value (Last + 1) in '0' .. '9'
                  then
                     Last := Last + 1;
                     while Last <= Value'Last
                       and then Value (Last) in '0' .. '9'
                     loop
                        Last := Last + 1;
                     end loop;
                  end if;
               end if;

               declare
                  Raw   : constant String := Value (Pos .. Last - 1);
                  Query : constant String :=
                    (if Host_Pos = 0 then Raw & "@" & Def_Srv else Raw);
                  Actor : Dasyure_Storage.Text;
                  UID   : Dasyure_Storage.Text;
                  Code  : constant Integer :=
                    Dasyure_S2S_HTTP.Webfinger_Request_Signed
                      (Config, User, Query, Actor, UID);
               begin
                  Dasyure_Log.Debug_XULF
                    (Context => "queue.note.mention",
                     Event   => "lookup",
                     Reason  => "mention-webfinger",
                     File    => "src/activitypub/dasyure_queue.adb",
                     Line    => 2107,
                     Site    => "xulf-f1c2560e-24e6-4d83-82ad-888e86efe5f4",
                     Extra   =>
                       Dasyure_Log.Field ("raw", Raw)
                       & Dasyure_Log.Field ("query", Query)
                       & Dasyure_Log.Field ("status", Code)
                       & Dasyure_Log.Field
                         ("actor",
                          (if To_String (Actor) = ""
                           then "n/a"
                           else To_String (Actor)))
                       & Dasyure_Log.Field
                         ("uid",
                          (if To_String (UID) = ""
                           then "n/a"
                           else To_String (UID))),
                     Required_Fields => "raw,query,status,actor,uid");

                  if Code >= 200
                    and then Code <= 299
                    and then To_String (Actor) /= ""
                    and then To_String (UID) /= ""
                  then
                     declare
                        Name : constant String := "@" & To_String (UID);
                     begin
                        Append_Mention_Tag
                          (Tags, To_String (Actor), Name);
                        Append
                          (Result,
                           "<span class=""h-card""><a href="""
                           & To_String (Actor)
                           & """ class=""u-url mention"">"
                           & Name
                           & "</a></span>");
                     end;
                  else
                     Dasyure_Log.Debug_XULF
                       (Context => "queue.note.mention",
                        Event   => "unresolved",
                        Reason  => "webfinger-did-not-resolve",
                        File    => "src/activitypub/dasyure_queue.adb",
                        Line    => 2140,
                        Site    => "xulf-4c7872ac-ae0f-49e5-9bbf-af0b2e963997",
                        Extra   =>
                          Dasyure_Log.Field ("raw", Raw)
                          & Dasyure_Log.Field ("query", Query)
                          & Dasyure_Log.Field ("status", Code)
                          & Dasyure_Log.Field
                            ("actor",
                             (if To_String (Actor) = ""
                              then "n/a"
                              else To_String (Actor)))
                          & Dasyure_Log.Field
                            ("uid",
                             (if To_String (UID) = ""
                              then "n/a"
                              else To_String (UID))),
                        Required_Fields => "raw,query,status,actor,uid");
                     Append (Result, Raw);
                  end if;
               end;

               Pos := Last;
            end;
         elsif Value (Pos) = '#'
           and then Pos < Value'Last
           and then Is_Hashtag_Character (Value (Pos + 1))
         then
            declare
               Last : Natural := Pos + 1;
            begin
               while Last <= Value'Last
                 and then Is_Hashtag_Character (Value (Last))
               loop
                  Last := Last + 1;
               end loop;

               declare
                  Raw  : constant String := Value (Pos .. Last - 1);
                  Name : constant String :=
                    Ada.Characters.Handling.To_Lower (Raw);
                  Href : constant String :=
                    To_String (Config.Baseurl)
                    & "?t="
                    & Name (Name'First + 1 .. Name'Last);
                  Tag : Dasyure_JSON.Value := Create_Object;
               begin
                  Tag := Dasyure_JSON.With_Field (Tag, "type", Dasyure_JSON.Create ("Hashtag"));
                  Dasyure_JSON.Set_Field (Tag, "href", Href);
                  Dasyure_JSON.Set_Field (Tag, "name", Name);
                  Append (Tags, Tag);

                  Append
                    (Result,
                     "<a href="""
                     & Href
                     & """ class=""mention hashtag"" rel=""tag"">"
                     & Raw
                     & "</a>");
               end;

               Pos := Last;
            end;
         else
            Append (Result, Value (Pos));
            Pos := Pos + 1;
         end if;
      end loop;

      if not Ends_With_SNAC_Block (To_String (Result)) then
         Append (Result, "<br>");
      end if;

      return To_String (Result);
   end Note_Content_With_Tags;

   procedure Append_Mention_Recipients
     (Tags         : Dasyure_JSON.Value;
      Scope        : String;
      To_List      : in out Dasyure_JSON.Value;
      CC_List      : in out Dasyure_JSON.Value)
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Tags) /= Dasyure_JSON.Array_Value then
         return;
      end if;

      declare
         Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Tags);
      begin
         for Index in 1 .. Length (Arr) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Arr, Index);
               Href : constant String := String_Field (Item, "href");
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                 and then String_Field (Item, "type") = "Mention"
                 and then Href /= ""
               then
                  if Scope = "mentioned" then
                     case Dasyure_Note_Audience_Helpers.Mention_Bucket
                       (Scope, Value_Contains (To_List, Href))
                     is
                        when Dasyure_Note_Audience_Helpers.Audience_To =>
                           Append_Unique_JSON (To_List, Href);
                        when Dasyure_Note_Audience_Helpers.Audience_CC =>
                           Append_Unique_JSON (CC_List, Href);
                        when Dasyure_Note_Audience_Helpers.Audience_None =>
                           null;
                     end case;
                     Dasyure_Log.Debug_XULF
                       (Context => "queue.note.mention",
                        Event   => "recipient",
                        Reason  => "mentioned-scope-to",
                        File    => "src/activitypub/dasyure_queue.adb",
                        Line    => 2229,
                        Site    => "xulf-14680396-2ebe-4294-8bc4-f8f4b3ccb951",
                        Extra   =>
                          Dasyure_Log.Field ("scope", Scope)
                          & Dasyure_Log.Field ("recipient-list", "to")
                          & Dasyure_Log.Field ("actor", Href),
                        Required_Fields => "scope,recipient-list,actor");
                  else
                     case Dasyure_Note_Audience_Helpers.Mention_Bucket
                       (Scope, Value_Contains (To_List, Href))
                     is
                        when Dasyure_Note_Audience_Helpers.Audience_To =>
                           Append_Unique_JSON (To_List, Href);
                        when Dasyure_Note_Audience_Helpers.Audience_CC =>
                           Append_Unique_JSON (CC_List, Href);
                        when Dasyure_Note_Audience_Helpers.Audience_None =>
                           null;
                     end case;
                     Dasyure_Log.Debug_XULF
                       (Context => "queue.note.mention",
                        Event   => "recipient",
                        Reason  => "public-scope-cc",
                        File    => "src/activitypub/dasyure_queue.adb",
                        Line    => 2233,
                        Site    => "xulf-0cb45138-3c5e-4d2a-927e-d15a2b51a490",
                        Extra   =>
                          Dasyure_Log.Field ("scope", Scope)
                          & Dasyure_Log.Field ("recipient-list", "cc")
                          & Dasyure_Log.Field ("actor", Href),
                        Required_Fields => "scope,recipient-list,actor");
                  end if;
               end if;
            end;
         end loop;
      end;
   end Append_Mention_Recipients;

   function Media_Type (URL : String) return String is
   begin
      return Dasyure_Content_Type_Helpers.Attachment_Media_Type (URL);
   end Media_Type;

   function Attachment_List
     (URLs : String) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Result : Dasyure_JSON.Value := Create_Array;
      Start  : Positive := URLs'First;

      procedure Add_Line (Line : String) is
         Sep : constant Natural :=
           Ada.Strings.Fixed.Index (Line, "" & ASCII.HT);
      begin
         if Sep = 0 then
            Add_Attachment (Result, Line, "");
         else
            Add_Attachment
              (Result,
               Line (Line'First .. Sep - 1),
               Line (Sep + 1 .. Line'Last));
         end if;
      end Add_Line;
   begin
      while Start <= URLs'Last loop
         declare
            Stop : Natural := Start;
         begin
            while Stop <= URLs'Last and then URLs (Stop) /= ASCII.LF loop
               Stop := Stop + 1;
            end loop;

            Add_Line (URLs (Start .. Stop - 1));
            exit when Stop > URLs'Last;
            Start := Stop + 1;
         end;
      end loop;

      return Result;
   end Attachment_List;

   function Is_Stored_Group
     (Config : Dasyure_Server_Config.Server_Config;
      Href   : String) return Boolean
   is
      Cached : Dasyure_JSON.Value;
   begin
      return Href /= ""
        and then Dasyure_Storage.Get_Object (Config, Href, Cached)
        and then String_Field (Cached, "type") = "Group"
        and then String_Field (Cached, "id") = Href;
   end Is_Stored_Group;

   --  A post in a group names the group in its text: the audience is a
   --  field most software drops, and a reply from there that names no
   --  one but the author left the group's thread.  The mention is a line
   --  at the end, small; a text that already links the group gets none.
   function With_Group_Footer
     (Config : Dasyure_Server_Config.Server_Config;
      HTML   : String;
      Group  : String) return String
   is
      Escaped : constant String := Dasyure_Markdown_Render.HTML_Escape (Group);
   begin
      if Group = ""
        or else Ada.Strings.Fixed.Index (HTML, "href=""" & Escaped & """") > 0
      then
         return HTML;
      end if;
      return HTML
        & "<p><small>cc: <span class=""h-card""><a href=""" & Escaped
        & """ class=""u-url mention"">"
        & Dasyure_Markdown_Render.HTML_Escape
            (Dasyure_Counter_Delivery.Handle_Of (Config, Group))
        & "</a></span></small></p>";
   end With_Group_Footer;

   --  The title of a post in a community: the first line of its text,
   --  at a new post and at every edit alike.
   function Page_Title (Content : String) return String is
      Line_End : constant Natural :=
        Ada.Strings.Fixed.Index (Content, (1 => ASCII.LF));
      First_Line : constant String :=
        Ada.Strings.Fixed.Trim
          ((if Line_End = 0 then Content
            else Content (Content'First .. Line_End - 1)),
           Ada.Strings.Both);
      Title : constant String :=
        Ada.Strings.Fixed.Trim
          (Ada.Strings.Fixed.Trim
             (First_Line, Ada.Strings.Maps.To_Set ("#*_ "),
              Ada.Strings.Maps.Null_Set),
           Ada.Strings.Both);
   begin
      return
        (if Title'Length > 200
         then Title (Title'First .. Title'First + 199)
         elsif Title = "" then "(untitled)" else Title);
   end Page_Title;

   function Msg_Note
     (Config      : Dasyure_Server_Config.Server_Config;
      User        : Dasyure_Storage.User;
      Content     : String;
      Scope       : String;
      In_Reply_To : String;
      Published   : String;
      Lang        : String;
      Attachments : String;
      Content_Type : String := "text/markdown";
      Community    : String := "";
      Group        : String := "")
      return Dasyure_JSON.Value
   is separate;

   function Msg_Quote
     (Note      : Dasyure_JSON.Value;
      Quoted_ID : String) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Marker : constant String := "<p class=""quote-inline"">";
      Inline : constant String :=
        Marker & "RE: <a href="""
        & Dasyure_Markdown_Render.HTML_Escape (Quoted_ID) & """>"
        & Dasyure_Markdown_Render.HTML_Escape (Quoted_ID) & "</a></p>";
      Result : Dasyure_JSON.Value := Note;
      Tags   : Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Object_Field (Note, "tag")) = Array_Value
         then Object_Field (Note, "tag") else Create_Array);
      Link   : Dasyure_JSON.Value := Create_Object;
      Linked : Boolean := False;

      function Quoting (Text : String) return String is
        (if Ada.Strings.Fixed.Index (Text, Marker) /= 0 then Text
         else Inline & Text);

      --  Into a new map: the one being walked is not written to.
      Map : Dasyure_JSON.Value := Create_Object;

      procedure Quote_Map_Entry (Name : String; Value : Dasyure_JSON.Value)
      is
      begin
         Set_Field
           (Map, Name,
            (if Dasyure_JSON.Kind (Value) = String_Value
             then Create (Quoting (String'(Get (Value)))) else Value));
      end Quote_Map_Entry;
   begin
      if Dasyure_JSON.Kind (Note) /= Object_Value or else Quoted_ID = "" then
         return Note;
      end if;
      Set_Field (Result, "quote", Quoted_ID);
      Set_Field (Result, "quoteUri", Quoted_ID);
      Set_Field (Result, "_misskey_quote", Quoted_ID);
      Set_Field (Result, "content", Quoting (String_Field (Note, "content")));
      if Dasyure_JSON.Kind (Object_Field (Note, "contentMap")) = Object_Value
      then
         Iterate (Object_Field (Note, "contentMap"), Quote_Map_Entry'Access);
         Set_Field (Result, "contentMap", Map);
      end if;
      for Index in 1 .. Length (Tags) loop
         Linked := Linked
           or else (String_Field (Get (Tags, Index), "type") = "Link"
                    and then String_Field (Get (Tags, Index), "href") =
                      Quoted_ID);
      end loop;
      if not Linked then
         Link := With_Field (Link, "type", Create ("Link"));
         Set_Field
           (Link, "mediaType",
            "application/ld+json; "
            & "profile=""https://www.w3.org/ns/activitystreams""");
         Set_Field (Link, "href", Quoted_ID);
         Set_Field (Link, "name", "RE: " & Quoted_ID);
         Append (Tags, Link);
         Set_Field (Result, "tag", Tags);
      end if;
      return Result;
   end Msg_Quote;

   function Followed_Group_Choices
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      package Choice_Vectors is new Ada.Containers.Indefinite_Vectors
        (Positive, String);
      package Sorting is new Choice_Vectors.Generic_Sorting;
      Groups : constant Dasyure_JSON.Value :=
        Dasyure_Groups.Federation.Followed_Groups
          (Dasyure_Group_Port.For_Reader (Config, User));
      Keys   : Choice_Vectors.Vector;
      Result : Dasyure_JSON.Value := Create_Array;
   begin
      --  "acct" & LF & "id": sorting the pairs sorts by acct.
      for Index in 1 .. Length (Groups) loop
         declare
            ID : constant String := String_Field (Get (Groups, Index), "id");
         begin
            if ID /= "" then
               Keys.Append
                 (Dasyure_Counter_Delivery.Handle_Of (Config, ID)
                  & ASCII.LF & ID);
            end if;
         end;
      end loop;
      Sorting.Sort (Keys);
      for Key of Keys loop
         declare
            Cut    : constant Natural :=
              Ada.Strings.Fixed.Index (Key, (1 => ASCII.LF));
            Choice : Dasyure_JSON.Value := Create_Object;
         begin
            Set_Field (Choice, "id", Key (Cut + 1 .. Key'Last));
            Set_Field (Choice, "acct", Key (Key'First .. Cut - 1));
            Append (Result, Choice);
         end;
      end loop;
      return Result;
   end Followed_Group_Choices;

   function Mentioned_Communities
     (Config : Dasyure_Server_Config.Server_Config;
      Note   : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Result : Dasyure_JSON.Value := Create_Array;
      Tags   : constant Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Note) = Dasyure_JSON.Object_Value
           and then Dasyure_JSON.Has_Field (Note, "tag")
         then Dasyure_JSON.Field (Note, "tag")
         else Create_Array);
   begin
      if Dasyure_JSON.Kind (Tags) /= Dasyure_JSON.Array_Value then
         return Result;
      end if;
      for Index in 1 .. Length (Tags) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Tags, Index);
            Href : constant String := String_Field (Item, "href");
         begin
            if String_Field (Item, "type") = "Mention"
              and then not Value_Contains (Result, Href)
              and then Is_Stored_Group (Config, Href)
            then
               Append (Result, Create (Href));
            end if;
         end;
      end loop;
      return Result;
   end Mentioned_Communities;

   function Msg_Question
     (Config       : Dasyure_Server_Config.Server_Config;
      User         : Dasyure_Storage.User;
      Content      : String;
      Options_Text : String;
      End_Seconds  : Natural;
      Multiple     : Boolean := False;
      Attachments  : String := "";
      Content_Type : String := "text/markdown")
      return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Options : Dasyure_JSON.Value := Create_Array;
      Replies : Dasyure_JSON.Value := Create_Object;
      Seen : String_Vectors.Vector;
      Max : Natural := Config.Max_Poll_Options;
      Max_Line : constant Natural := Config.Max_Poll_Option_Length;
      Start : Positive := Options_Text'First;
      --  A poll is for the followers (owner, 2026-12-20): what it is and
      --  where it goes are one decision.
      Msg : Dasyure_JSON.Value :=
        Msg_Note
          (Config, User, Content, "followers", "", "", "", Attachments,
           Content_Type);

      function Truncated (Value : String) return String is
      begin
         if Value'Length > Max_Line then
            if Max_Line = 0 then
               return "...";
            end if;

            return Value (Value'First .. Value'First + Max_Line - 1) & "...";
         end if;

         return Value;
      end Truncated;

      procedure Add_Option (Raw : String) is
         Value : constant String := Truncated (Raw);
         Already_Seen : Boolean := False;
      begin
         if Raw = "" or else Max = 0 then
            return;
         end if;

         for Existing of Seen loop
            if Existing = Value then
               Already_Seen := True;
               exit;
            end if;
         end loop;

         if not Already_Seen then
            declare
               Opt : Dasyure_JSON.Value := Create_Object;
            begin
               Seen.Append (Value);
               Opt := Dasyure_JSON.With_Field (Opt, "type", Dasyure_JSON.Create ("Note"));
               Dasyure_JSON.Set_Field (Opt, "name", Value);
               Dasyure_JSON.Set_Field (Opt, "replies", Replies);
               Append (Options, Opt);
               Max := Max - 1;
            end;
         end if;
      end Add_Option;
   begin
      Replies := Dasyure_JSON.With_Field (Replies, "type", Dasyure_JSON.Create ("Collection"));
      Dasyure_JSON.Set_Field (Replies, "totalItems", Integer'(0));

      while Start <= Options_Text'Last loop
         declare
            Stop : Natural := Start;
         begin
            while Stop <= Options_Text'Last
              and then Options_Text (Stop) /= ';'
            loop
               Stop := Stop + 1;
            end loop;

            Add_Option (Options_Text (Start .. Stop - 1));

            exit when Stop > Options_Text'Last;
            Start := Stop + 1;
         end;
      end loop;

      Msg := Dasyure_JSON.With_Field (Msg, "type", Dasyure_JSON.Create ("Question"));
      Dasyure_JSON.Unset_Field (Msg, "sourceContent");
      Dasyure_JSON.Set_Field (Msg, (if Multiple then "anyOf" else "oneOf"), Options);
      Dasyure_JSON.Set_Field (Msg, "endTime",
         ISO_UTC_At (Ada.Calendar.Clock + Duration (End_Seconds)));
      return Msg;
   end Msg_Question;

   function Msg_Update
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      ID : constant String := Object_ID (Object);
      Type_Name : constant String := Object_Type (Object);
      Msg_ID : constant String :=
        (if ID /= "" then ID & "/Update_" & Tid else "");
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Update",
           Msg_ID,
           To_String (User.Actor),
           "@now",
           Object);
   begin
      --  A Page is a post in a community: its edit goes where it went.
      if Type_Name in "Note" | "Page" then
         Dasyure_JSON.Set_Field (Msg, "to", Object_Field (Object, "to"));
         Dasyure_JSON.Set_Field (Msg, "cc", Object_Field (Object, "cc"));
         if Dasyure_JSON.Kind (Object_Field (Object, "audience")) /=
           Dasyure_JSON.Null_Value
         then
            Dasyure_JSON.Set_Field (Msg, "audience", Object_Field (Object, "audience"));
         end if;
      elsif Type_Name = "Person" then
         Dasyure_JSON.Set_Field (Msg, "to", Public_Address);
         Dasyure_JSON.Set_Field (Msg, "cc", Following_List (User));
      else
         Dasyure_JSON.Set_Field (Msg, "to", Public_Address);
      end if;

      return Msg;
   end Msg_Update;

   function Msg_Update_Note_Content
     (Config  : Dasyure_Server_Config.Server_Config;
      User    : Dasyure_Storage.User;
      Object  : Dasyure_JSON.Value;
      Content : String) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Result : Dasyure_JSON.Value := Object;
      Fresh : constant Dasyure_JSON.Value :=
        Msg_Note (Config, User, Content, "public", "", "", "", "");
      --  The edit keeps the group the post is in, and its line.
      Fresh_Content : constant String :=
        With_Group_Footer
          (Config, String_Field (Fresh, "content"),
           String_Field (Object, "audience"));

      procedure Update_Content_Map is
         Map : Dasyure_JSON.Value := Object_Field (Result, "contentMap");
         Found : Boolean := False;
         First_Key : Unbounded_String;

         procedure Capture_First (Name : String; Value : Dasyure_JSON.Value) is
            pragma Unreferenced (Value);
         begin
            if not Found then
               First_Key := To_Unbounded_String (Name);
               Found := True;
            end if;
         end Capture_First;
      begin
         if Dasyure_JSON.Kind (Map) /= Dasyure_JSON.Object_Value then
            return;
         end if;

         Dasyure_JSON.Iterate (Map, Capture_First'Access);

         if Found then
            Dasyure_JSON.Set_Field (Map, To_String (First_Key), Fresh_Content);
            Dasyure_JSON.Set_Field (Result, "contentMap", Map);
         end if;
      end Update_Content_Map;
   begin
      Dasyure_JSON.Set_Field (Result, "sourceContent", Content);
      Dasyure_JSON.Set_Field (Result, "content", Fresh_Content);
      Dasyure_JSON.Set_Field (Result, "updated", ISO_UTC_Now);
      if String_Field (Object, "type") = "Page" then
         Dasyure_JSON.Set_Field (Result, "name", Page_Title (Content));
      end if;
      --  The tags come from the new text, but an edit does not change
      --  whom the post is addressed to: a mention of someone it still
      --  goes to stays.  The reply's author and its group are mentioned
      --  by no text, and an edit used to drop them.
      declare
         Tags : Dasyure_JSON.Value := Array_Field (Fresh, "tag");
         Old_Tags : constant Dasyure_JSON.Value :=
           Array_Field (Object, "tag");
      begin
         for Index in 1 .. Length (Old_Tags) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Old_Tags, Index);
               Href : constant String := String_Field (Item, "href");
               Present : Boolean := False;
            begin
               for Other in 1 .. Length (Tags) loop
                  Present := Present
                    or else String_Field (Get (Tags, Other), "href") = Href;
               end loop;
               if String_Field (Item, "type") = "Mention"
                 and then Href /= ""
                 and then not Present
                 and then (Value_Contains (Object_Field (Object, "to"), Href)
                           or else Value_Contains
                             (Object_Field (Object, "cc"), Href))
               then
                  Append (Tags, Item);
               end if;
            end;
         end loop;
         Dasyure_JSON.Set_Field (Result, "tag", Tags);
      end;
      Update_Content_Map;
      --  An edit rewrites the content and the tags; a quote keeps both.
      return Msg_Quote (Result, String_Field (Object, "quote"));
   end Msg_Update_Note_Content;

   function Enqueue_Note_Activity
     (Config              : Dasyure_Server_Config.Server_Config;
      User                : Dasyure_Storage.User;
      Object              : Dasyure_JSON.Value;
      Downstream_Activity : String) return Boolean
   is
   begin
      if Downstream_Activity not in "Create" | "Update" then
         return False;
      elsif Downstream_Activity = "Update" then
         --  A local edit is write-ahead logged with its complete object.  The
         --  user-queue worker applies canonical storage and all downstream
         --  projections in FIFO order before acknowledging this Message job.
         return Dasyure_Queue_Publisher.Publish_Pending_Status_Update
           (To_String (Config.Basedir),
            To_String (User.UID),
            Msg_Update (User, Object));
      elsif Downstream_Activity = "Create" then
         return Dasyure_Storage.Enqueue_Message
           (User, Msg_Create (User, Object));
      else
         return Dasyure_Storage.Enqueue_Message
           (User, Msg_Update (User, Object));
      end if;
   end Enqueue_Note_Activity;

   function Enqueue_Actor_Update
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User) return Boolean
   is
      use Dasyure_JSON;
      Actor : constant Dasyure_JSON.Value :=
        Read
          (Dasyure_Actor.Actor_JSON (User, Config));
      Update : Dasyure_JSON.Value := Msg_Update (User, Actor);
      Port : constant Dasyure_Group_Port.Reader :=
        Dasyure_Group_Port.For_Reader (Config, User);
      Followed : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Get (Following_List (User));
      Kept : String_Vectors.Vector;
   begin
      if not Dasyure_Storage.Overwrite_Object
        (Config, To_String (User.Actor), Actor)
      then
         return False;
      end if;

      --  A community takes only what can be announced in it, and a
      --  profile is not: Lemmy answers 400.  It reads the profile itself.
      for Index in 1 .. Length (Followed) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Followed, Index);
            Followed_Object : Dasyure_JSON.Value;
         begin
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
              and then not
                (Port.Followed_Actor (String'(Get (Item)), Followed_Object)
                 and then String_Field (Followed_Object, "type") = "Group")
            then
               Add_Unique (Kept, String'(Get (Item)));
            end if;
         end;
      end loop;
      Dasyure_JSON.Set_Field (Update, "cc", String_Array (Kept));

      return Dasyure_Storage.Enqueue_Message (User, Update);
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "queue.actor-update",
            Event   => "enqueue-failed",
            Reason  => "actor-update-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 2834,
            Extra   =>
              Dasyure_Log.Field ("action", "enqueue-actor-update")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", To_String (User.Actor))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "true"));
         return False;
   end Enqueue_Actor_Update;

   function Msg_Admiration
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Object : String;
      Type_Name : String;
      Date_Mode : String := "@now") return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Target : Dasyure_JSON.Value;
      To_List : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Atto   : Unbounded_String := Null_Unbounded_String;
      Prefix : constant String :=
        (if Type_Name = "Like" then "l"
         elsif Type_Name = "Dislike" then "d"
         elsif Type_Name = "Announce" then "a"
         elsif Type_Name = "EmojiReact" then "e"
         else "");
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           Type_Name,
           To_String (User.Actor)
             & "/"
             & Prefix
             & "/"
             & GNAT.MD5.Digest (Object),
           To_String (User.Actor),
           Date_Mode,
           Dasyure_JSON.Create (Object));
   begin
      if Prefix = "" then
         return Dasyure_JSON.Create_Null;
      end if;

      if not Dasyure_Storage.Get_Object (Config, Object, Target) then
         declare
            Ignored : constant Integer :=
              Timeline_Request (Config, User, Object);
         begin
            null;
         end;
      end if;

      if not Dasyure_Storage.Get_Object (Config, Object, Target) then
         Dasyure_Log.Debug_XULF
           (Context => "queue.compose",
            Event   => "skipped",
            Reason  => "admiration-target-missing",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 2880,
            Site    => "xulf-0e4249aa-af2c-5a88-b5e9-c549d0d39dd0",
            Extra   =>
              Dasyure_Log.Field ("action", "compose-admiration")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("object-id", Object)
              & Dasyure_Log.Field ("type", Type_Name)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "action,uid,object-id,type,retry");
         return Dasyure_JSON.Create_Null;
      end if;

      Atto := To_Unbounded_String (Attributed_To (Target));
      To_List := Create_Array;

      if Type_Name = "Announce" and then Is_Public (Target) then
         Append (To_List, Create (Public_Address));
      end if;

      if To_String (Atto) /= "" then
         Append (To_List, Create (To_String (Atto)));
      end if;

      --  A vote on a community's post goes to the community as well, as a
      --  reply does: Lemmy and NodeBB count it there and pass it on.
      if Type_Name /= "Announce" then
         declare
            Community : constant String :=
              Dasyure_Groups.Federation.Reply_Audience
                (Dasyure_Group_Port.For_Reader (Config, User), Target);
         begin
            if Community /= "" and then Community /= To_String (Atto) then
               Append (To_List, Create (Community));
               Dasyure_JSON.Set_Field (Msg, "audience", Community);
            end if;
         end;
      end if;

      Dasyure_JSON.Set_Field (Msg, "to", To_List);
      return Msg;
   end Msg_Admiration;

   function Msg_Announce
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Object : String;
      Date_Mode : String := "@now") return Dasyure_JSON.Value
   is
   begin
      return Msg_Admiration (Config, User, Object, "Announce", Date_Mode);
   end Msg_Announce;

   function Msg_Like
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Object : String;
      Date_Mode : String := "@now") return Dasyure_JSON.Value
   is
   begin
      return Msg_Admiration (Config, User, Object, "Like", Date_Mode);
   end Msg_Like;

   function Msg_Dislike
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Object : String;
      Date_Mode : String := "@now") return Dasyure_JSON.Value
   is
   begin
      return Msg_Admiration (Config, User, Object, "Dislike", Date_Mode);
   end Msg_Dislike;

   function Emoji_Map_Value
     (Config : Dasyure_Server_Config.Server_Config;
      Name   : String) return String is
   begin
      return Dasyure_Emoji_Content.Emoji_Map_Value (Config, Name);
   end Emoji_Map_Value;

   function Msg_Emoji_React
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Object : String;
      Emoji  : String;
      Date_Mode : String := "@now") return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Target : Dasyure_JSON.Value;
      Eid : constant String := Strip_Surrounding_Colons (Emoji);
      Shortname : constant String := ":" & Eid & ":";
      Emoji_Value : constant String :=
        Dasyure_Emoji_Content.Resolve_Emoji_URL
          (Config, Emoji_Map_Value (Config, Shortname));
      Content : Unbounded_String := To_Unbounded_String (Shortname);
      Msg : Dasyure_JSON.Value :=
        Msg_Admiration (Config, User, Object, "EmojiReact", Date_Mode);
      Accounts : Dasyure_JSON.Value := Create_Array;
      Tags : Dasyure_JSON.Value := Create_Array;
   begin
      if Eid = "" or else Dasyure_JSON.Kind (Msg) /= Dasyure_JSON.Object_Value then
         return Dasyure_JSON.Create_Null;
      end if;

      if not Dasyure_Storage.Get_Object (Config, Object, Target) then
         return Dasyure_JSON.Create_Null;
      end if;

      if Emoji_Value = "" then
         if Has_Non_ASCII (Eid) then
            Content := To_Unbounded_String (Eid);
         else
            return Dasyure_JSON.Create_Null;
         end if;
      elsif Starts_With (Emoji_Value, "https://")
        or else Starts_With (Emoji_Value, "http://")
      then
         declare
            Tag  : Dasyure_JSON.Value := Create_Object;
            Icon : Dasyure_JSON.Value := Create_Object;
         begin
            Icon := Dasyure_JSON.With_Field (Icon, "type", Dasyure_JSON.Create ("Image"));
            Dasyure_JSON.Set_Field (Icon, "mediaType", Media_Type (Emoji_Value));
            Dasyure_JSON.Set_Field (Icon, "url", Emoji_Value);
            Dasyure_JSON.Set_Field (Tag, "icon", Icon);
            Dasyure_JSON.Set_Field (Tag, "id", Emoji_Value);
            Dasyure_JSON.Set_Field (Tag, "name", Shortname);
            Tag := Dasyure_JSON.With_Field (Tag, "type", Dasyure_JSON.Create ("Emoji"));
            Append (Tags, Tag);
         end;
      else
         Content := To_Unbounded_String (Emoji_Value);
      end if;

      Append (Accounts, Create (To_String (User.Actor)));
      Dasyure_JSON.Set_Field (Msg, "content", To_String (Content));
      Dasyure_JSON.Set_Field (Msg, "accounts", Accounts);
      Dasyure_JSON.Set_Field (Msg, "attributedTo", Attributed_To (Target));
      Dasyure_JSON.Set_Field (Msg, "accountId", To_String (User.UID));
      Dasyure_JSON.Set_Field (Msg, "tag", Tags);
      return Msg;
   end Msg_Emoji_React;

   function Msg_Assist
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Object : String) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Target : Dasyure_JSON.Value;
      To_List : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Atto   : Unbounded_String := Null_Unbounded_String;
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Accept",
           To_String (User.Actor) & "/a/" & GNAT.MD5.Digest (Object),
           To_String (User.Actor),
           "@now",
           Dasyure_JSON.Create (Object));
   begin
      if not Dasyure_Storage.Get_Object (Config, Object, Target) then
         declare
            Ignored : constant Integer :=
              Timeline_Request (Config, User, Object);
         begin
            null;
         end;
      end if;

      if not Dasyure_Storage.Get_Object (Config, Object, Target) then
         Dasyure_Log.Debug_XULF
           (Context => "queue.compose",
            Event   => "skipped",
            Reason  => "assist-target-missing",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 3030,
            Site    => "xulf-b2ff3348-60e7-52c1-9910-f291def6176f",
            Extra   =>
              Dasyure_Log.Field ("action", "compose-assist")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("object-id", Object)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "action,uid,object-id,retry");
         return Dasyure_JSON.Create_Null;
      end if;

      Atto := To_Unbounded_String (Attributed_To (Target));
      To_List := Create_Array;

      if Is_Public (Target) then
         Append (To_List, Create (Public_Address));
      end if;

      if To_String (Atto) /= "" then
         Append (To_List, Create (To_String (Atto)));
      end if;

      Dasyure_JSON.Set_Field (Msg, "to", To_List);
      return Msg;
   end Msg_Assist;

   function Emoji_Reaction_Object
     (User    : Dasyure_Storage.User;
      Message : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      Result : Dasyure_JSON.Value := Copy_JSON (Message);
   begin
      Dasyure_JSON.Set_Field (Result, "attributedTo", To_String (User.Actor));
      Result := Dasyure_JSON.With_Field (Result, "type", Dasyure_JSON.Create ("EmojiReact"));
      return Result;
   end Emoji_Reaction_Object;

   function Post_Message_To_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String;
      Msg    : Dasyure_JSON.Value) return Boolean
   is separate;

   function Enqueue_Output_By_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String;
      Msg    : Dasyure_JSON.Value) return Boolean
   is
      Inbox : constant String :=
        Dasyure_S2S_HTTP.Get_Actor_Inbox (Config, User, Actor, True);
   begin
      if Inbox = "" then
         Dasyure_Log.Debug_XULF
           (Context => "queue.output",
            Event   => "enqueue-skipped",
            Reason  => "missing-inbox",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 3093,
            Site    => "xulf-711dc02f-babe-466f-a495-83f32e0e999c",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", Actor)
              & Dasyure_Log.Field ("inbox", "(missing)")
              & Dasyure_Log.Field ("message-type", String_Field (Msg, "type"))
              & Dasyure_Log.Field ("message-id", String_Field (Msg, "id"))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "uid,actor,inbox,message-type,message-id,retry");
         return True;
      end if;

      return Dasyure_Storage.Enqueue_Output
        (Config, User, Msg, Inbox, Target_Actor => Actor);
   end Enqueue_Output_By_Actor;

   procedure Add_Unique
     (List  : in out String_Vectors.Vector;
      Value : String)
   is
   begin
      if Value = "" then
         return;
      end if;

      for Existing of List loop
         if Existing = Value then
            return;
         end if;
      end loop;

      List.Append (Value);
   end Add_Unique;

   function String_Array
     (Values : String_Vectors.Vector) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Result : Dasyure_JSON.Value := Create_Array;
   begin
      for Value of Values loop
         Append (Result, Create (Value));
      end loop;

      return Result;
   end String_Array;

   function Following_List
     (User : Dasyure_Storage.User) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      Result : String_Vectors.Vector;
      Root : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "following");
      Search : Dasyure_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Search_Open : Boolean := False;
   begin
      if not Dasyure_FS.Exists (Root) then
         return String_Array (Result);
      end if;

      Dasyure_FS.Start_Search
        (Search, Root, "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);
      Search_Open := True;

      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);
         declare
            Path : constant String := Ada.Directories.Full_Name (Ent);
            --  Empty when the file went after the listing: an unfollow
            --  that came meanwhile, nothing to read.
            Text : constant String := Read_File (Path);
         begin
            if Text /= "" then
               Add_Unique (Result, String_Field (Read (Text), "object"));
            end if;
         exception
            when Error : others =>
               Dasyure_Log.Error_XULF
                 (Context => "queue.following",
                  Event   => "record-skipped",
                  Reason  => "following-record-exception",
                  File    => "src/activitypub/dasyure_queue.adb",
                  Line    => 3241,
                  Extra   =>
                    Dasyure_Log.Field ("action", "read-following-list")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("path", Path)
                    & Dasyure_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Dasyure_Log.Field ("retry", "false"));
         end;
      end loop;

      Dasyure_FS.End_Search (Search);
      Search_Open := False;
      return String_Array (Result);
   exception
      when Error : others =>
         if Search_Open then
            Dasyure_FS.End_Search (Search);
         end if;
         Dasyure_Log.Error_XULF
           (Context => "queue.following",
            Event   => "scan-failed",
            Reason  => "following-list-scan-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 3249,
            Extra   =>
              Dasyure_Log.Field ("action", "read-following-list")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("root", Root)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"));

         return String_Array (Result);
   end Following_List;

   function Object_Type (Value : Dasyure_JSON.Value) return String is
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
         return String_Field (Value, "type", "(null)");
      end if;

      return "(null)";
   end Object_Type;

   function Object_ID (Value : Dasyure_JSON.Value) return String is
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
         return String'(Dasyure_JSON.Get (Value));
      elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
         return String_Field (Value, "id");
      end if;

      return "";
   end Object_ID;

   procedure Set_Content_Warning
     (Note : in out Dasyure_JSON.Value; Warning : String)
   is
      Title : constant String := Ada.Strings.Fixed.Trim (Warning, Ada.Strings.Both);
   begin
      if String_Field (Note, "type") = "Page" then
         if Title /= "" then
            Dasyure_JSON.Set_Field
              (Note, "name",
               (if Title'Length > 200
                then Title (Title'First .. Title'First + 199) else Title));
         end if;
      else
         Dasyure_JSON.Set_Field (Note, "summary", Warning);
         Dasyure_JSON.Set_Field (Note, "sensitive", True);
      end if;
   end Set_Content_Warning;

   function Object_Target (Value : Dasyure_JSON.Value) return String is
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
         declare
            Nested : constant Dasyure_JSON.Value :=
              Object_Field (Value, "object");
         begin
            return Object_ID (Nested);
         end;
      end if;

      return Object_ID (Value);
   end Object_Target;

   function In_Reply_To (Value : Dasyure_JSON.Value) return String is
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
         return Object_ID (Object_Field (Value, "inReplyTo"));
      end if;

      return "";
   end In_Reply_To;

   function Attributed_To (Value : Dasyure_JSON.Value) return String is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Value) /= Dasyure_JSON.Object_Value then
         return "";
      end if;

      declare
         Actor : constant Dasyure_JSON.Value := Object_Field (Value, "attributedTo");
      begin
         if Dasyure_JSON.Kind (Actor) = Dasyure_JSON.String_Value then
            return String'(Dasyure_JSON.Get (Actor));
         elsif Dasyure_JSON.Kind (Actor) = Dasyure_JSON.Object_Value then
            return String_Field (Actor, "id");
         elsif Dasyure_JSON.Kind (Actor) = Dasyure_JSON.Array_Value then
            declare
               Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Actor);
            begin
               for Index in 1 .. Length (Arr) loop
                  declare
                     Item : constant Dasyure_JSON.Value := Get (Arr, Index);
                  begin
                     if Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                       and then String_Field (Item, "type") = "Person"
                       and then String_Field (Item, "id") /= ""
                     then
                        return String_Field (Item, "id");
                     end if;
                  end;
               end loop;
            end;
         end if;
      end;

      return String_Field (Value, "actor");
   end Attributed_To;

   function Matches (Value, Pattern : String) return Boolean is
      Start : Positive := Pattern'First;
      Stop  : Natural;
   begin
      loop
         Stop := Ada.Strings.Fixed.Index
           (Pattern (Start .. Pattern'Last), "|");

         if Stop = 0 then
            return Value = Pattern (Start .. Pattern'Last);
         elsif Value = Pattern (Start .. Stop - 1) then
            return True;
         end if;

         Start := Stop + 1;
      end loop;
   end Matches;

   function Value_Contains
     (Value  : Dasyure_JSON.Value;
      Needle : String) return Boolean
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
         return String'(Dasyure_JSON.Get (Value)) = Needle;
      elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
         declare
            Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
         begin
            for Index in 1 .. Length (Arr) loop
               if Value_Contains (Get (Arr, Index), Needle) then
                  return True;
               end if;
            end loop;
         end;
      end if;

      return False;
   end Value_Contains;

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
      Object  : Dasyure_JSON.Value;
      Actor   : String)
      return Dasyure_Inbound_Disposition_Helpers.Audience_Class
   is
      Followers : constant String :=
        (if Actor = "" then "" else Actor & "/followers");
      Addressed : constant Dasyure_JSON.Value :=
        (if String_Field (Message, "type") in "Create" | "Update"
           and then Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
           and then Has_Addressing (Object)
         then Object
         else Message);
   begin
      if Is_Public_To (Addressed) then
         return Dasyure_Inbound_Disposition_Helpers.Public_Audience;
      elsif Is_Public (Addressed) then
         return Dasyure_Inbound_Disposition_Helpers.Unlisted_Audience;
      elsif Followers /= ""
        and then
          Value_Contains (Object_Field (Addressed, "to"), Followers)
      then
         return Dasyure_Inbound_Disposition_Helpers
           .Followers_Only_Audience;
      end if;
      return Dasyure_Inbound_Disposition_Helpers.Direct_Audience;
   end Inbound_Audience;

   function Lower (Value : String) return String is
      Result : String := Value;
   begin
      for Ch of Result loop
         Ch := Ada.Characters.Handling.To_Lower (Ch);
      end loop;

      return Result;
   end Lower;

   function Strip_HTML (Value : String) return String is
      Result : Unbounded_String;
      In_Tag : Boolean := False;
      Last_Space : Boolean := False;

      procedure Add_Space is
      begin
         if not Last_Space then
            Append (Result, ' ');
            Last_Space := True;
         end if;
      end Add_Space;
   begin
      for Ch of Value loop
         if Ch = '<' then
            In_Tag := True;
            Add_Space;
         elsif Ch = '>' then
            In_Tag := False;
            Add_Space;
         elsif not In_Tag then
            if Ch = ' ' or else Ch = ASCII.HT
              or else Ch = ASCII.LF or else Ch = ASCII.CR
            then
               Add_Space;
            else
               Append (Result, Ch);
               Last_Space := False;
            end if;
         end if;
      end loop;

      return To_String (Result);
   end Strip_HTML;

   function Content_Match
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value) return Boolean
   is
      Path : constant String :=
        Ada.Directories.Compose
          (To_String (Config.Basedir), "filter_reject.txt");
      Content : constant String := String_Field (Object, "content");
      Normal  : constant String := Lower (Strip_HTML (Content));
      --  A Lemmy post that is a link has a title and no text.  The name
      --  of a Note is a vote in a poll, and no title.
      Title   : constant String :=
        (if Object_Type (Object) = "Note" then ""
         else Lower (Strip_HTML (String_Field (Object, "name"))));
   begin
      if (Content = "" and then Title = "")
        or else not Dasyure_FS.Exists (Path)
      then
         return False;
      end if;

      declare
         Data  : constant String := Read_File (Path);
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
                     Pattern : constant String :=
                       Lower
                         (Ada.Strings.Fixed.Trim
                            (Data (Start .. Last), Ada.Strings.Both));
                  begin
                     if Pattern /= ""
                       and then
                         (GNAT.Regpat.Match (Pattern, Normal)
                          or else
                            (Title /= ""
                             and then GNAT.Regpat.Match (Pattern, Title)))
                     then
                        return True;
                     end if;
                  exception
                     when GNAT.Regpat.Expression_Error =>
                        null;
                  end;
               end if;

               exit when Stop = 0;
               Start := Stop + 1;
            end;
         end loop;
      end;

      return False;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "queue.filter",
            Event   => "content-match-failed",
            Reason  => "content-match-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 3514,
            Extra   =>
              Dasyure_Log.Field ("action", "match-content")
              & Dasyure_Log.Field ("pattern-path", Path)
              & Dasyure_Log.Field
                ("content-bytes", Integer (Content'Length))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return False;
   end Content_Match;

   function Hashtag_Config_Match
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value;
      Field  : String) return Boolean
   is
      use Dasyure_JSON;
      Config : constant Dasyure_JSON.Value := User_Config (User);
      Wanted  : constant Dasyure_JSON.Value := Object_Field (Config, Field);
      Tags    : constant Dasyure_JSON.Value := Object_Field (Object, "tag");
   begin
      if Dasyure_JSON.Kind (Wanted) /= Dasyure_JSON.Array_Value
        or else Dasyure_JSON.Kind (Tags) /=
        Dasyure_JSON.Array_Value
      then
         return False;
      end if;

      declare
         WArr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Wanted);
         TArr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Tags);
      begin
         for TIndex in 1 .. Length (TArr) loop
            declare
               Tag : constant Dasyure_JSON.Value := Get (TArr, TIndex);
               Name : constant String := Lower (String_Field (Tag, "name"));
            begin
               if String_Field (Tag, "type") = "Hashtag" and then Name /= "" then
                  for WIndex in 1 .. Length (WArr) loop
                     declare
                        Wanted_Name : constant Dasyure_JSON.Value :=
                          Get (WArr, WIndex);
                     begin
                        if Dasyure_JSON.Kind (Wanted_Name) = Dasyure_JSON.String_Value
                          and then Lower (String'(Dasyure_JSON.Get (Wanted_Name))) = Name
                        then
                           return True;
                        end if;
                     end;
                  end loop;
               end if;
            end;
         end loop;
      end;

      return False;
   end Hashtag_Config_Match;

   function Hashtag_Blocked
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value) return Boolean
   is
   begin
      return Hashtag_Config_Match (User, Object, "blocked_hashtags");
   end Hashtag_Blocked;

   function Timeline_Request_Canonical
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String;
      Canonical_ID : out Dasyure_Storage.Text;
      Level  : Natural := 0) return Integer
   is separate;

   function Timeline_Request
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String;
      Level  : Natural := 0) return Integer
   is
      Canonical_ID : Dasyure_Storage.Text;
   begin
      return Timeline_Request_Canonical
        (Config, User, ID, Canonical_ID, Level);
   end Timeline_Request;


   function Hashtag_Followed
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value) return Boolean
   is
   begin
      return Hashtag_Config_Match (User, Object, "followed_hashtags");
   end Hashtag_Followed;

   --  Booster: whose boost brought Object, "" when it is not shown as a
   --  boost (a relay's, a group's).  Boost_Reader: the UID whose Home this
   --  job already gave the boost, "" for nobody.  Who has the boost, or
   --  gets it from a job of their own because they follow Booster, does not
   --  get the post beside it.
   procedure Followed_Hashtag_Distribute
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value;
      Booster : String;
      Boost_Reader : String;
      Parent_Job_ID : String;
      Parent_Order_Key : String)
   is
      function Has_Boost
        (UID : String; Local_User : Dasyure_Storage.User) return Boolean is
        (Booster /= ""
         and then
           (UID = Boost_Reader
            or else
              (Dasyure_Storage.Is_Following (Local_User, Booster)
               --  A silenced booster's boost is dropped: the hashtag is
               --  then the only way the post comes.
               and then not Dasyure_Storage.Is_Silenced
                 (Local_User, Booster))));

      ID : constant String := String_Field (Object, "id");
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Search : Dasyure_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Search_Open : Boolean := False;
      Nobody : Dasyure_Storage.User;
   begin
      --  A community's message reaches its readers through the groups
      --  timeline, never Home, hashtag or not.
      if ID = ""
        or else Dasyure_JSON.Kind (Object_Field (Object, "tag")) /=
          Dasyure_JSON.Array_Value
        or else not Dasyure_FS.Exists (User_Root)
        or else Dasyure_Groups.Federation.Community_Of
          (Dasyure_Group_Port.For_Reader (Config, Nobody), Object) /= ""
      then
         return;
      end if;

      Dasyure_FS.Start_Search
        (Search, User_Root, "",
         [Ada.Directories.Directory => True, others => False]);
      Search_Open := True;
      Search_Open := True;

      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);
         declare
            UID : constant String := Ada.Directories.Simple_Name (Ent);
            Local_User : Dasyure_Storage.User;
         begin
            if UID /= "."
              and then UID /= ".."
              and then Dasyure_Storage.Open_User
                (Config, UID, Local_User)
              and then Hashtag_Followed (Local_User, Object)
              and then not Has_Boost (UID, Local_User)
            then
               declare
                  Projection : constant Dasyure_JSON.Value :=
                    Dasyure_Status_Projection.Timeline.For_Timeline
                      (Config, Local_User, Object);
               begin
               if Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value
                 or else not Publish_User_Projection
                   (Config, Local_User,
                    Dasyure_Local_Delivery.Home_Timeline,
                    ID, ID, Projection,
                    Dasyure_Local_Delivery.Status_Projection,
                    Parent_Job_ID, Parent_Order_Key)
               then
                  Dasyure_Log.Error_XULF
                    (Context => "queue.hashtag",
                     Event   => "distribute-failed",
                     Reason  => "timeline-add-failed",
                     File    => "src/activitypub/dasyure_queue.adb",
                     Line    => 3979,
                     Extra   =>
                       Dasyure_Log.Field ("action", "distribute-hashtag")
                       & Dasyure_Log.Field ("uid", UID)
                       & Dasyure_Log.Field ("object-id", ID)
                       & Dasyure_Log.Field ("retry", "true"));
               else
                  Dasyure_Log.Debug_XULF
                    (Context => "queue.hashtag",
                     Event   => "distributed",
                     Reason  => "followed-hashtag-match",
                     File    => "src/activitypub/dasyure_queue.adb",
                     Line    => 3990,
                     Site    => "xulf-993b694f-79f5-5ab6-8d82-38a55636a022",
                     Extra   =>
                       Dasyure_Log.Field ("action", "distribute-hashtag")
                       & Dasyure_Log.Field ("uid", UID)
                       & Dasyure_Log.Field ("object-id", ID)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields => "action,uid,object-id,retry");
               end if;
               end;
            end if;
         end;
      end loop;

      Dasyure_FS.End_Search (Search);
      Search_Open := False;
   exception
      when Error : others =>
         if Search_Open then
            Dasyure_FS.End_Search (Search);
         end if;
         Dasyure_Log.Error_XULF
           (Context => "queue.hashtag",
            Event   => "distribute-failed",
            Reason  => "followed-hashtag-scan-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 4011,
            Extra   =>
              Dasyure_Log.Field ("action", "distribute-hashtag")
              & Dasyure_Log.Field ("object-id", ID)
              & Dasyure_Log.Field ("user-root", User_Root)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "true"));
   end Followed_Hashtag_Distribute;

   function Is_Emoji_Reaction
     (Message : Dasyure_JSON.Value) return Boolean
   is
      use Dasyure_JSON;
      Content : constant String := String_Field (Message, "content");
      Tag     : constant Dasyure_JSON.Value := Object_Field (Message, "tag");
   begin
      return String_Field (Message, "type") = "EmojiReact"
        or else (Content /= "" and then Content /= Heavy_Black_Heart_UTF8)
        or else
          (Dasyure_JSON.Kind (Tag) = Dasyure_JSON.Array_Value and then Length
            (Dasyure_JSON.Value'(Dasyure_JSON.Get (Tag))) > 0);
   end Is_Emoji_Reaction;

   function Read_ID_File (Path : String) return String is
      use Dasyure_JSON;
      Data : constant Dasyure_JSON.Value := Read (Read_File (Path));
   begin
      if Dasyure_JSON.Kind (Data) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Data, "id")
        and then Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "id"))
          = Dasyure_JSON.String_Value
      then
         return String'(Dasyure_JSON.Get (Data, "id"));
      end if;

      return "";
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "queue.list",
            Event   => "id-file-skipped",
            Reason  => "id-file-read-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 4035,
            Extra   =>
              Dasyure_Log.Field ("action", "read-id-file")
              & Dasyure_Log.Field ("path", Path)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return "";
   end Read_ID_File;

   function Follower_List
     (User : Dasyure_Storage.User) return String_Vectors.Vector
   is
      Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "followers");
      Index_Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "followers.idx");
      Search : Dasyure_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Result : String_Vectors.Vector;
      Search_Open : Boolean := False;

      procedure Add_Index_Followers is
         Data  : constant String := Read_File (Index_Path);
         Start : Natural := Data'First;
      begin
         while Start <= Data'Last loop
            declare
               Stop : constant Natural :=
                 Ada.Strings.Fixed.Index
                   (Source  => Data,
                    Pattern => String'(1 => ASCII.LF),
                    From    => Start);
               Last : constant Natural :=
                 (if Stop = 0 then Data'Last else Stop - 1);
            begin
               if Last >= Start and then Data (Start .. Last) /= "" then
                  Add_Unique (Result, Data (Start .. Last));
               end if;

               exit when Stop = 0;
               Start := Stop + 1;
            end;
         end loop;
      exception
         when Error : others =>
            Dasyure_Log.Error_XULF
              (Context => "queue.list",
               Event   => "followers-index-skipped",
               Reason  => "followers-index-read-exception",
               File    => "src/activitypub/dasyure_queue.adb",
               Line    => 4467,
               Extra   =>
                 Dasyure_Log.Field ("action", "read-followers-index")
                 & Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("path", Index_Path)
                 & Dasyure_Log.Field
                   ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Dasyure_Log.Field ("retry", "false"));
      end Add_Index_Followers;
   begin
      if Dasyure_FS.Exists_Under (To_String (User.Basedir), Index_Path) then
         Add_Index_Followers;
      end if;

      if not Dasyure_FS.Exists (Dir) then
         return Result;
      end if;

      Dasyure_FS.Start_Search
        (Search, Dir, "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);
      Search_Open := True;

      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);
         Add_Unique (Result, Read_ID_File (Ada.Directories.Full_Name (Ent)));
      end loop;

      Dasyure_FS.End_Search (Search);
      Search_Open := False;
      return Result;
   exception
      when Error : others =>
         if Search_Open then
            Dasyure_FS.End_Search (Search);
         end if;
         Dasyure_Log.Error_XULF
           (Context => "queue.list",
            Event   => "followers-scan-failed",
            Reason  => "followers-list-scan-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 4070,
            Extra   =>
              Dasyure_Log.Field ("action", "read-followers-list")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("dir", Dir)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"));

         return Result;
   end Follower_List;

   function Following_Actor_List
     (User : Dasyure_Storage.User) return String_Vectors.Vector
   is
      use Dasyure_JSON;
      Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "following");
      Search : Dasyure_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Result : String_Vectors.Vector;
      Started : Boolean := False;
   begin
      if not Dasyure_FS.Exists (Dir) then
         return Result;
      end if;

      Dasyure_FS.Start_Search
        (Search, Dir, "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);
      Started := True;

      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);
         declare
            Path : constant String := Ada.Directories.Full_Name (Ent);
            --  Empty when the file went after the listing: an unfollow
            --  that came meanwhile, nothing to read.
            Text : constant String := Read_File (Path);
         begin
            if Text /= "" then
               declare
                  Item : constant Dasyure_JSON.Value := Read (Text);
                  Actor : Unbounded_String := Null_Unbounded_String;
               begin
                  if String_Field (Item, "type") = "Accept" then
                     Actor := To_Unbounded_String (String_Field (Item, "actor"));
                  elsif String_Field (Item, "type") = "Follow" then
                     Actor := To_Unbounded_String
                       (Object_ID (Object_Field (Item, "object")));
                  end if;

                  if To_String (Actor) /= "" then
                     Add_Unique (Result, To_String (Actor));
                  end if;
               end;
            end if;
         exception
            when Error : others =>
               Dasyure_Log.Error_XULF
                 (Context => "queue.list",
                  Event   => "following-actor-skipped",
                  Reason  => "following-actor-record-exception",
                  File    => "src/activitypub/dasyure_queue.adb",
                  Line    => 4114,
                  Extra   =>
                    Dasyure_Log.Field ("action", "read-following-actors")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("path", Path)
                    & Dasyure_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Dasyure_Log.Field ("retry", "false"));
         end;
      end loop;

      Dasyure_FS.End_Search (Search);
      return Result;
   exception
      when Error : others =>
         if Started then
            Dasyure_FS.End_Search (Search);
         end if;
         Dasyure_Log.Error_XULF
           (Context => "queue.list",
            Event   => "following-actors-scan-failed",
            Reason  => "following-actors-scan-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 4129,
            Extra   =>
              Dasyure_Log.Field ("action", "read-following-actors")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("dir", Dir)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"));

         return Result;
   end Following_Actor_List;

   function Migrate_Account
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Target : String := "") return Boolean
   is separate;

   function Repair_Following
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User) return Boolean
   is
      Actors : constant String_Vectors.Vector := Following_Actor_List (User);
      OK : Boolean := True;
   begin
      for Actor of Actors loop
         if not Follow_Actor (Config, User, Actor) then
            OK := False;
         end if;
      end loop;

      return OK;
   end Repair_Following;

   function Resettle_Contacts
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User) return Boolean
   is
      Followers : constant String_Vectors.Vector := Follower_List (User);
      Following : constant String_Vectors.Vector :=
        Following_Actor_List (User);
      OK        : Boolean := True;
      Following_Enqueued : Natural := 0;
      Following_Failed : Natural := 0;
      Followers_Enqueued : Natural := 0;
      Followers_Failed : Natural := 0;
      Seen : String_Vectors.Vector;

      pragma Unreferenced (Config);

      procedure Enqueue_Follow
        (Actor    : String;
         Enqueued : in out Natural;
         Failed   : in out Natural)
      is
         Follow : Dasyure_JSON.Value :=
           Msg_Follow_Known_Actor (User, Actor);
      begin
         for Existing of Seen loop
            if Existing = Actor then
               return;
            end if;
         end loop;
         Seen.Append (Actor);

         if Dasyure_JSON.Kind (Follow) = Dasyure_JSON.Object_Value then
            Dasyure_JSON.Set_Field (Follow, "instance_single_attempt", True);
         end if;

         if Dasyure_JSON.Kind (Follow) = Dasyure_JSON.Object_Value
           and then Dasyure_Storage.Enqueue_Message (User, Follow)
         then
            Enqueued := Enqueued + 1;
         else
            Failed := Failed + 1;
            OK := False;
         end if;
      end Enqueue_Follow;
   begin
      Dasyure_Log.Debug_XULF
        (Context => "queue.resettle",
         Event   => "begin",
         Reason  => "resettle-requested",
         File    => "src/activitypub/dasyure_queue.adb",
         Line    => 4515,
         Site    => "xulf-49d286f3-fd42-4e2e-b9c9-69f38ff74781",
         Extra   =>
           Dasyure_Log.Field ("action", "resettle-contacts")
           & Dasyure_Log.Field ("uid", To_String (User.UID))
           & Dasyure_Log.Field ("actor", To_String (User.Actor))
           & Dasyure_Log.Field
             ("following-count", Integer (Following.Length))
           & Dasyure_Log.Field ("follower-count", Integer (Followers.Length))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,following-count,follower-count,retry");

      for Actor of Following loop
         Enqueue_Follow (Actor, Following_Enqueued, Following_Failed);
      end loop;

      for Actor of Followers loop
         Enqueue_Follow (Actor, Followers_Enqueued, Followers_Failed);
      end loop;

      Dasyure_Log.Debug_XULF
        (Context => "queue.resettle",
         Event   => "summary",
         Reason  => "resettle-complete",
         File    => "src/activitypub/dasyure_queue.adb",
         Line    => 4561,
         Site    => "xulf-58847b3a-c6dc-42f1-8ef8-b393701d9f1e",
         Extra   =>
           Dasyure_Log.Field ("action", "resettle-contacts")
           & Dasyure_Log.Field ("uid", To_String (User.UID))
           & Dasyure_Log.Field ("actor", To_String (User.Actor))
           & Dasyure_Log.Field
             ("following-enqueued", Integer (Following_Enqueued))
           & Dasyure_Log.Field
             ("following-failed", Integer (Following_Failed))
           & Dasyure_Log.Field
             ("followers-enqueued", Integer (Followers_Enqueued))
           & Dasyure_Log.Field
             ("followers-failed", Integer (Followers_Failed))
           & Dasyure_Log.Field ("ok", Boolean'Image (OK))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,following-enqueued,following-failed,"
           & "followers-enqueued,followers-failed,ok,retry");

      return OK;
   end Resettle_Contacts;

   function Ping_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String) return Boolean
   is
      Actor_Object : Dasyure_JSON.Value;
      Status : constant Integer :=
        Dasyure_S2S_HTTP.Actor_Request (Config, User, Actor, Actor_Object);
   begin
      if Status < 200 or else Status > 299 then
         return False;
      end if;

      return Post_Message_To_Actor (Config, User, Actor, Msg_Ping (User, Actor));
   end Ping_Actor;

   function Accept_Follower
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String) return Boolean
   is
      Follow : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
   begin
      Dasyure_JSON.Set_Field (Follow, "type", String'("Follow"));
      Dasyure_JSON.Set_Field (Follow, "actor", Actor);
      Dasyure_JSON.Set_Field (Follow, "object", To_String (User.Actor));
      return Post_Message_To_Actor
        (Config, User, Actor, Msg_Accept (User, Follow, Actor));
   end Accept_Follower;

   function Follow_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String) return Boolean
   is
      Follow : constant Dasyure_JSON.Value :=
        Msg_Follow (Config, User, Actor);
      Real_Actor : constant String :=
        Object_ID (Object_Field (Follow, "object"));
   begin
      if Dasyure_JSON.Kind (Follow) /= Dasyure_JSON.Object_Value
        or else Real_Actor = ""
      then
         return False;
      end if;

      --  Nobody follows themselves: no one would answer such a Follow,
      --  and the user would be flagged for the silence.
      if Real_Actor = To_String (User.Actor) then
         Dasyure_Log.Info_XULF
           (Context => "queue.follow",
            Event   => "refused",
            Reason  => "follow-of-oneself",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", Real_Actor)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,actor,retry");
         return False;
      end if;

      return Dasyure_Storage.Add_Following (Config, User, Real_Actor, Follow)
        and then Post_Message_To_Actor (Config, User, Real_Actor, Follow);
   end Follow_Actor;

   function Block_Account
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String;
      Origin : String := "client") return Boolean is
   begin
      --  The row is written first: whatever the severing manages to
      --  do, the account is blocked from here on.
      if not Dasyure_Storage.Block_Actor (User, Actor, Origin)
      then
         return False;
      end if;
      Sever_Follows (Config, User, Actor);
      return True;
   end Block_Account;

   function Delete_Local_User
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Reason : String := "administrator-request") return Boolean
   is
      Base : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Basedir);
      User : Dasyure_Storage.User;
      Told_Everyone : Boolean := True;
   begin
      if UID = "" or else not Dasyure_Storage.Open_User (Config, UID, User)
      then
         return False;
      end if;

      --  The administrator's account is not deletable, by anybody, from
      --  anywhere.  Not as a courtesy to whoever is holding the button:
      --  the account named in the configuration is the one the instance
      --  answers to, and an instance whose administrator does not exist
      --  has no way back -- no page that could recreate it, because
      --  every page that could is behind being that account.
      --
      --  Here rather than in the panel, because the command-line path
      --  would otherwise still do it, and a rule that one caller
      --  observes is not a rule.
      if Dasyure_Instance_Health_Helpers.Is_Instance_Admin
        (UID, Ada.Strings.Unbounded.To_String (Config.Admin_Account))
      then
         Dasyure_Log.Error_XULF
           (Context => "user.delete",
            Event   => "refused",
            Reason  => "administrator-account",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 3509,
            Site    => "xulf-4d9f2a08-63be-4c17-a5e0-8b1d7f36c2a9",
            Extra   =>
              Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field ("action", "delete-local-user")
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,action,retry");
         return False;
      end if;

      --  Tell the remote side first, while the account still exists to
      --  sign with.  A failure here is reported but does not stop the
      --  removal: somebody asking to be deleted does not have to wait
      --  for an unreachable instance to acknowledge it.
      declare
         use Dasyure_JSON;
         Following : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Contact_List (User, "following");
      begin
         for Index in 1 .. Length (Following) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Following, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                 and then not Unfollow_Actor
                   (Config, User, String'(Dasyure_JSON.Get (Item)))
               then
                  Told_Everyone := False;
               end if;
            end;
         end loop;
      end;

      --  The tombstone outlives the account and is what stops the name
      --  being handed to somebody else.
      declare
         Grave_Dir : constant String :=
           Ada.Directories.Compose (Base, "grave");
         Grave_File : constant String :=
           Ada.Directories.Compose (Grave_Dir, GNAT.MD5.Digest (UID));
      begin
         --  A moved account's grave also names where it went, and its
         --  tombstone says so.
         if not Dasyure_FS.Create_Path_Under (Base, Grave_Dir)
           or else not Dasyure_FS.Write_Text_File_Under
             (Base, Grave_File,
              UID & ASCII.LF
              & (if Ada.Strings.Unbounded.Length (User.Moved_To) > 0
                 then Ada.Strings.Unbounded.To_String (User.Moved_To) & ASCII.LF
                 else ""))
         then
            return False;
         end if;
      end;

      --  Out of user/ in one rename, so the account is gone the moment
      --  this returns.  Then the files, which is the part that may take
      --  a while and may fail.
      declare
         Aside_Dir : constant String :=
           Ada.Directories.Compose (Base, "deleted_user");
         Aside : constant String := Ada.Directories.Compose (Aside_Dir, UID);
         Home  : constant String :=
           Ada.Strings.Unbounded.To_String (User.Basedir);
      begin
         if not Dasyure_FS.Create_Path_Under (Base, Aside_Dir) then
            return False;
         end if;
         if not Dasyure_FS.Rename_Under (Base, Home, Aside) then
            return False;
         end if;
         --  The federated view's worker stops for them; the timeline
         --  index memory goes too, without checkpointing files that are
         --  about to be deleted.
         Dasyure_Federated_View.Forget (UID);
         Dasyure_Timeline_Index.Forget_Owner (Home);
         Dasyure_FS.Delete_Tree (Aside);
      end;

      Dasyure_Log.Info_XULF
        (Context => "user.delete",
         Event   => "removed",
         Reason  => Reason,
         File    => "src/activitypub/dasyure_queue.adb",
         Line    => 3553,
         Site    => "xulf-1e7b4c93-2a56-4f08-9d31-7c6a0b5e2f84",
         Extra   =>
           Dasyure_Log.Field ("uid", UID)
           & Dasyure_Log.Field ("action", "delete-local-user")
           & Dasyure_Log.Field
               ("unfollows-federated", (if Told_Everyone then "all" else "partial"))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields => "uid,action,unfollows-federated,retry");
      return True;
   exception
      when others =>
         return False;
   end Delete_Local_User;

   procedure Retire_Moved_Accounts
     (Config : Dasyure_Server_Config.Server_Config)
   is
      Now : constant Long_Long_Integer :=
        Long_Long_Integer
          (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock));

      procedure One (UID : String) is
         User : Dasyure_Storage.User;
      begin
         if not Dasyure_Storage.Open_User (Config, UID, User)
           or else Ada.Strings.Unbounded.Length (User.Moved_To) = 0
           or else Now - User.Moved_At < Moved_Account_Days * 86_400
         then
            return;
         end if;
         if Delete_Local_User (Config, UID) then
            Dasyure_Log.Info_XULF
              (Context => "user.delete",
               Event   => "retired",
               Reason  => "moved-account-days-elapsed",
               File    => "src/activitypub/dasyure_queue.adb",
               Line    => 1,
               Extra   =>
                 Dasyure_Log.Field ("uid", UID)
                 & Dasyure_Log.Field
                     ("moved-to", Ada.Strings.Unbounded.To_String (User.Moved_To))
                 & Dasyure_Log.Field ("days", Moved_Account_Days)
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields => "uid,moved-to,days,retry");
         else
            Dasyure_Log.Error_XULF
              (Context => "user.delete",
               Event   => "retire-failed",
               Reason  => "moved-account-not-deleted",
               File    => "src/activitypub/dasyure_queue.adb",
               Line    => 1,
               Extra   =>
                 Dasyure_Log.Field ("uid", UID)
                 & Dasyure_Log.Field ("retry", "next-sweep"),
               Required_Fields => "uid,retry");
         end if;
      exception
         when others =>
            null;
      end One;
   begin
      Dasyure_Storage.For_Each_Local_User (Config, One'Access);
   end Retire_Moved_Accounts;

   function Unfollow_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String) return Boolean
   is
      Follow : Dasyure_JSON.Value;
   begin
      if not Dasyure_Storage.Get_Following (User, Actor, Follow) then
         Dasyure_Log.Debug_XULF
           (Context => "queue.unfollow",
            Event   => "skipped",
            Reason  => "not-following",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 3981,
            Site    => "xulf-fb3df270-89a1-4fcd-a453-47367f96b458",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", Actor),
            Required_Fields => "uid,actor");
         return True;
      end if;

      declare
         --  Until the Accept comes the record is the Follow itself, and
         --  the Undo is of it; once accepted, the Accept carries it.
         Undo : constant Dasyure_JSON.Value :=
           Msg_Undo
             (User,
              (if String_Field (Follow, "type") = "Follow" then Follow
               else Object_Field (Follow, "object")));
      begin
         --  Written down first: the graph repair never follows back
         --  someone the user left.
         Dasyure_Graph_Repair.Unfollowed (Config, User, Actor);
         return Dasyure_Storage.Delete_Following (User, Actor)
           and then Post_Message_To_Actor (Config, User, Actor, Undo);
      end;
   end Unfollow_Actor;


   function Remove_Follower
     (User        : Dasyure_Storage.User;
      Actor       : String;
      Tell_Remote : Boolean := True) return Boolean
   is
      Done : Boolean;
   begin
      if Actor = "" or else not Dasyure_Storage.Is_Follower (User, Actor) then
         return False;
      end if;

      --  Tell them before forgetting, so a delivery that still has them
      --  as a follower is the one carrying the Reject.  An instance that
      --  is dead gets nothing: the queue does not send there.
      Done :=
        not Tell_Remote
        or else Dasyure_Storage.Enqueue_Message
          (User, Msg_Reject_Follow (User, Actor));
      if not Done then
         Dasyure_Log.Error_XULF
           (Context => "queue.block",
            Event   => "sever-failed",
            Reason  => "reject-enqueue-failed",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 2,
            Site    => "xulf-9d21b6c4-7f30-4a58-b9e2-4c0a7d51f836",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", Actor)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,actor,retry");
      end if;

      Done := Dasyure_Storage.Delete_Follower (User, Actor);
      if not Done then
         Dasyure_Log.Error_XULF
           (Context => "queue.block",
            Event   => "sever-failed",
            Reason  => "delete-follower-failed",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 3,
            Site    => "xulf-9d21b6c4-7f30-4a58-b9e2-4c0a7d51f836",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", Actor)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,actor,retry");
      end if;
      return Done;
   end Remove_Follower;

   procedure Sever_Follows
     (Config      : Dasyure_Server_Config.Server_Config;
      User        : Dasyure_Storage.User;
      Actor       : String;
      Tell_Remote : Boolean := True)
   is
      Done : Boolean;
   begin
      if Actor = "" then
         return;
      end if;

      --  Ours first: Unfollow_Actor sends the Undo and forgets them.
      if Dasyure_Storage.Is_Following (User, Actor) then
         Done :=
           (if Tell_Remote then Unfollow_Actor (Config, User, Actor)
            else Dasyure_Storage.Delete_Following (User, Actor));
         if not Done then
            Dasyure_Log.Error_XULF
              (Context => "queue.block",
               Event   => "sever-failed",
               Reason  => "unfollow-failed",
               File    => "src/activitypub/dasyure_queue.adb",
               Line    => 1,
               Site    => "xulf-9d21b6c4-7f30-4a58-b9e2-4c0a7d51f836",
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("actor", Actor)
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "uid,actor,retry");
         end if;
      end if;

      --  Theirs: Remove_Follower does nothing when they are not one.
      Done := Remove_Follower (User, Actor, Tell_Remote);

      --  A request still waiting for an answer is answered by the block.
      if Dasyure_Storage.Is_Pending_Follower (User, Actor) then
         Done := Dasyure_Storage.Delete_Pending_Follower (User, Actor);
         pragma Unreferenced (Done);
      end if;
   end Sever_Follows;


   procedure Sever_Instance_Follows
     (Config : Dasyure_Server_Config.Server_Config;
      Host   : String)
   is
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Search      : Dasyure_FS.Search_Type;
      Dir_Entry   : Ada.Directories.Directory_Entry_Type;
      Filter      : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Directory => True, others => False];
      Search_Open : Boolean := False;

      procedure Sever_For (User : Dasyure_Storage.User; Cache : String) is
         Items : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Contact_List (User, Cache);
      begin
         if Dasyure_JSON.Kind (Items) /= Dasyure_JSON.Array_Value then
            return;
         end if;

         for Index in 1 .. Dasyure_JSON.Length (Items) loop
            declare
               Actor : constant String :=
                 String_Field (Dasyure_JSON.Get (Items, Index), "id");
            begin
               if Actor /= ""
                 and then Dasyure_URL_Helpers.Normalize_Host
                   (Dasyure_URL_Helpers.Hostname_From_URL (Actor)) = Host
               then
                  Sever_Follows
                    (Config, User, Actor, Tell_Remote => False);
               end if;
            end;
         end loop;
      end Sever_For;
   begin
      if Host = "" or else not Dasyure_FS.Exists (User_Root) then
         return;
      end if;

      Dasyure_FS.Start_Search (Search, User_Root, "*", Filter);
      Search_Open := True;
      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Dir_Entry);
         declare
            UID  : constant String :=
              Ada.Directories.Simple_Name (Dir_Entry);
            User : Dasyure_Storage.User;
         begin
            if UID /= "." and then UID /= ".."
              and then Dasyure_Storage.Open_User (Config, UID, User)
            then
               Sever_For (User, "following");
               Sever_For (User, "followers");
            end if;
         end;
      end loop;
      Dasyure_FS.End_Search (Search);
      Search_Open := False;
   exception
      when others =>
         if Search_Open then
            Dasyure_FS.End_Search (Search);
         end if;
   end Sever_Instance_Follows;

   function Delete_Status
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value;
      ID     : String) return Boolean
   is
      Tombstone : Dasyure_JSON.Value :=
        Dasyure_JSON.Create_Object;
      Delete : Dasyure_JSON.Value;
      To_List : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;

      function Contains (Value : String) return Boolean is
         use Dasyure_JSON;
      begin
         for Index in 1 .. Length (To_List) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (To_List, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                 and then String'(Dasyure_JSON.Get (Item)) = Value
               then
                  return True;
               end if;
            end;
         end loop;

         return False;
      end Contains;

      procedure Append_Unique (Value : String) is
         use Dasyure_JSON;
      begin
         if not Contains (Value) then
            To_List := Dasyure_JSON.With_Element (To_List, Create (Value));
         end if;
      end Append_Unique;

      procedure Append_Audience_Field (Field_Name : String) is
         use Dasyure_JSON;
         Value : constant Dasyure_JSON.Value := Object_Field (Object, Field_Name);
      begin
         case Dasyure_JSON.Kind (Value) is
            when Dasyure_JSON.String_Value =>
               Append_Unique (Dasyure_JSON.Get (Value));
            when Dasyure_JSON.Array_Value =>
               declare
                  Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
               begin
                  for Index in 1 .. Length (Arr) loop
                     declare
                        Item : constant Dasyure_JSON.Value := Get (Arr, Index);
                     begin
                        if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
                           Append_Unique (Dasyure_JSON.Get (Item));
                        end if;
                     end;
                  end loop;
               end;
            when others =>
               null;
         end case;
      end Append_Audience_Field;

      --  The indexes hold full ids: the actors who liked or boosted, and
      --  the replies, whose authors are told too.
      procedure Append_Involved_Actors
        (Refs : Dasyure_JSON.Value;
         Values_Are_Objects : Boolean := False)
      is
         use Dasyure_JSON;
      begin
         if Dasyure_JSON.Kind (Refs) /= Dasyure_JSON.Array_Value then
            return;
         end if;

         declare
            Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Refs);
         begin
            for Index in 1 .. Length (Arr) loop
               declare
                  Ref : constant Dasyure_JSON.Value := Get (Arr, Index);
               begin
                  if Dasyure_JSON.Kind (Ref) = Dasyure_JSON.String_Value then
                     declare
                        Ref_ID : constant String := Dasyure_JSON.Get (Ref);
                        Reply  : Dasyure_JSON.Value;
                     begin
                        if not Values_Are_Objects then
                           Append_Unique (Ref_ID);
                        elsif Dasyure_Storage.Get_Object
                          (Config, Ref_ID, Reply)
                          and then Attributed_To (Reply) /= ""
                        then
                           Append_Unique (Attributed_To (Reply));
                        end if;
                     end;
                  end if;
               end;
            end loop;
         end;
      end Append_Involved_Actors;
   begin
      if ID = "" or else not Is_Message_Mine (User, ID) then
         return False;
      end if;

      Tombstone := Dasyure_JSON.With_Field (Tombstone, "type", Dasyure_JSON.Create ("Tombstone"));
      Dasyure_JSON.Set_Field (Tombstone, "id", ID);

      Delete := Msg_Base
        (User,
         "Delete",
         "@object",
         To_String (User.Actor),
         "@now",
         Tombstone);
      Append_Unique (Public_Address);
      Append_Audience_Field ("to");
      Append_Audience_Field ("cc");
      Append_Involved_Actors (Dasyure_Storage.Object_Likes (Config, ID));
      Append_Involved_Actors (Dasyure_Storage.Object_Announces (Config, ID));
      Append_Involved_Actors
        (Dasyure_Storage.Object_Children (Config, ID),
         Values_Are_Objects => True);
      Dasyure_JSON.Set_Field (Delete, "to", To_List);

      --  The durable message worker publishes every local_delivery tombstone
      --  before it removes canonical and legacy state.  The C2S handler must
      --  not mutate a materialized view or delete its source ahead of that
      --  commit point.
      return Dasyure_Storage.Enqueue_Message (User, Delete);
   end Delete_Status;

   function Authorize_Follow_Request
     (Config  : Dasyure_Server_Config.Server_Config;
      User    : Dasyure_Storage.User;
      Actor   : String;
      Message : Dasyure_JSON.Value) return Boolean
   is
      Follow_Message : Dasyure_JSON.Value := Copy_JSON (Message);
      Follow_ID : constant String := String_Field (Follow_Message, "id");
      Reply : constant Dasyure_JSON.Value :=
        Msg_Accept (User, Follow_Message, Actor);
   begin
      if Actor = ""
        or else Follow_ID = ""
        or else Dasyure_JSON.Kind (Message) /= Dasyure_JSON.Object_Value
      then
         return False;
      end if;

      if not Dasyure_Storage.Enqueue_Message (User, Reply) then
         return False;
      end if;

      if not Dasyure_JSON.Has_Field (Follow_Message, "published") then
         Dasyure_JSON.Set_Field (Follow_Message, "published", ISO_UTC_Now);
      end if;

      return (Dasyure_Storage.Object_Exists (Config, Follow_ID)
              or else Dasyure_Storage.Add_Object
                (Config, Follow_ID, Follow_Message))
        and then Dasyure_Storage.Add_Follower (Config, User, Actor)
        and then Dasyure_Storage.Delete_Pending_Follower (User, Actor);
   end Authorize_Follow_Request;

   function Reject_Follow_Request
     (User    : Dasyure_Storage.User;
      Actor   : String;
      Message : Dasyure_JSON.Value) return Boolean
   is
      Reply : Dasyure_JSON.Value;
   begin
      if Actor = "" then
         return False;
      elsif String_Field (Message, "id") = "" then
         Reply := Msg_Reject_Follow (User, Actor);
      else
         declare
            --  The Follow as they sent it, by its id: what Mastodon
            --  finds the request by.
            Follow : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
         begin
            Dasyure_JSON.Set_Field (Follow, "id", String_Field (Message, "id"));
            Dasyure_JSON.Set_Field (Follow, "type", String'("Follow"));
            Dasyure_JSON.Set_Field (Follow, "actor", Actor);
            Dasyure_JSON.Set_Field (Follow, "object", To_String (User.Actor));
            Reply := Msg_Base
              (User, "Reject", "@dummy", To_String (User.Actor), "", Follow);
            Dasyure_JSON.Set_Field (Reply, "to", Actor);
         end;
      end if;
      return Dasyure_Storage.Enqueue_Message (User, Reply)
        and then Dasyure_Storage.Delete_Pending_Follower (User, Actor);
   end Reject_Follow_Request;

   function Boost_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      Boost : constant Dasyure_JSON.Value :=
        Msg_Announce (Config, User, ID);
   begin
      if Dasyure_JSON.Kind (Boost) /= Dasyure_JSON.Object_Value then
         return False;
      end if;

      return Dasyure_Storage.Enqueue_Message (User, Boost)
        and then Dasyure_Storage.Timeline_Admire_Object
          (Config, User, ID, To_String (User.Actor), False);
   end Boost_Object;

   function Dislike_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      Dislike : constant Dasyure_JSON.Value :=
        Msg_Dislike (Config, User, ID);
   begin
      if Dasyure_JSON.Kind (Dislike) /= Dasyure_JSON.Object_Value then
         return False;
      end if;
      --  The activity federates; the membership array and the count follow
      --  from the counter delta the outbound worker publishes, exactly as
      --  for a Like.  The user cache is what makes the button light up.
      return Dasyure_Storage.Enqueue_Message (User, Dislike)
        and then Dasyure_Storage.Dislike_Object (Config, User, ID);
   end Dislike_Object;

   function Undislike_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      Stored : Dasyure_JSON.Value;
   begin
      if Dasyure_Storage.Get_Object (Config, ID, Stored) then
         declare
            Dislike : constant Dasyure_JSON.Value :=
              Msg_Dislike (Config, User, ID, "");
            Undo : Dasyure_JSON.Value := Msg_Undo (User, Dislike);
         begin
            if Dasyure_JSON.Kind (Dislike) = Dasyure_JSON.Object_Value
              and then Dasyure_JSON.Kind (Undo) = Dasyure_JSON.Object_Value
            then
               Dasyure_JSON.Set_Field
                 (Undo, "to", Object_Field (Dislike, "to"));
               if not Dasyure_Storage.Enqueue_Message (User, Undo) then
                  return False;
               end if;
            end if;
         end;
      end if;
      return Dasyure_Storage.Undislike_Object (User, ID);
   end Undislike_Object;

   function Like_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      Like : constant Dasyure_JSON.Value :=
        Msg_Like (Config, User, ID);
   begin
      if Dasyure_JSON.Kind (Like) /= Dasyure_JSON.Object_Value then
         return False;
      end if;

      return Dasyure_Storage.Enqueue_Message (User, Like)
        and then Dasyure_Storage.Timeline_Admire_Object
          (Config, User, ID, To_String (User.Actor), True);
   end Like_Object;

   function Assist_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      Assist : constant Dasyure_JSON.Value :=
        Msg_Assist (Config, User, ID);
   begin
      if Dasyure_JSON.Kind (Assist) /= Dasyure_JSON.Object_Value then
         return True;
      end if;

      return Dasyure_Storage.Enqueue_Message (User, Assist);
   end Assist_Object;

   function Unboost_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      Stored : Dasyure_JSON.Value;
   begin
      if Dasyure_Storage.Get_Object (Config, ID, Stored) then
         declare
            Announce : constant Dasyure_JSON.Value :=
              Msg_Announce (Config, User, ID, "");
            Undo : Dasyure_JSON.Value :=
              Msg_Undo (User, Announce);
         begin
            if Dasyure_JSON.Kind (Announce) = Dasyure_JSON.Object_Value
              and then Dasyure_JSON.Kind (Undo) = Dasyure_JSON.Object_Value
            then
               Dasyure_JSON.Set_Field (Undo, "to", Object_Field (Announce, "to"));
               if not Dasyure_Storage.Enqueue_Message (User, Undo) then
                  return False;
               end if;
            end if;
         end;
      end if;

      return Dasyure_Storage.Delete_User_Admire (User, ID)
        and then Dasyure_Storage.Unadmire_Object
        (Config, ID, To_String (User.Actor), False);
   end Unboost_Object;

   function Unlike_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      Stored : Dasyure_JSON.Value;
   begin
      if Dasyure_Storage.Get_Object (Config, ID, Stored) then
         declare
            Like : constant Dasyure_JSON.Value :=
              Msg_Like (Config, User, ID, "");
            Undo : Dasyure_JSON.Value :=
              Msg_Undo (User, Like);
         begin
            if Dasyure_JSON.Kind (Like) = Dasyure_JSON.Object_Value
              and then Dasyure_JSON.Kind (Undo) = Dasyure_JSON.Object_Value
            then
               Dasyure_JSON.Set_Field (Undo, "to", Object_Field (Like, "to"));
               if not Dasyure_Storage.Enqueue_Message (User, Undo) then
                  return False;
               end if;
            end if;
         end;
      end if;

      return Dasyure_Storage.Delete_User_Admire (User, ID)
        and then Dasyure_Storage.Unadmire_Object
        (Config, ID, To_String (User.Actor), True);
   end Unlike_Object;

   function Emoji_React_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String;
      Emoji  : String) return Boolean
   is
      Reaction : constant Dasyure_JSON.Value :=
        Msg_Emoji_React (Config, User, ID, Emoji);
   begin
      if Dasyure_JSON.Kind (Reaction) /= Dasyure_JSON.Object_Value then
         return False;
      end if;

      return Dasyure_Storage.Timeline_Emoji_React
          (Config, User, ID, Reaction)
        and then Dasyure_Storage.Enqueue_Message (User, Reaction);
   end Emoji_React_Object;

   function Emoji_Unreact_Object
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String;
      Emoji  : String) return Boolean
   is
      Reaction_ID : constant String :=
        To_String (User.Actor) & "/e/" & GNAT.MD5.Digest (ID);
      Stored : Dasyure_JSON.Value;
   begin
      if Dasyure_Storage.Get_Object (Config, ID, Stored) then
         declare
            Reaction : constant Dasyure_JSON.Value :=
              Msg_Emoji_React (Config, User, ID, Emoji, "");
            Undo : Dasyure_JSON.Value :=
              Msg_Undo (User, Reaction);
         begin
            if Dasyure_JSON.Kind (Reaction) = Dasyure_JSON.Object_Value
              and then Dasyure_JSON.Kind (Undo) = Dasyure_JSON.Object_Value
            then
               Dasyure_JSON.Set_Field (Undo, "to", Object_Field (Reaction, "to"));
               if not Dasyure_Storage.Enqueue_Message (User, Undo) then
                  return False;
               end if;
            end if;
         end;
      end if;

      return Dasyure_Storage.Delete_User_Admire (User, ID)
        and then Dasyure_Storage.Delete_Emoji_React
          (Config, ID, Reaction_ID);
   end Emoji_Unreact_Object;

   function Question_Command
     (Config       : Dasyure_Server_Config.Server_Config;
      User         : Dasyure_Storage.User;
      Options_Text : String) return Boolean
   is
      End_Seconds : constant Natural := 5 * 60;
      Question : constant Dasyure_JSON.Value :=
        Msg_Question (Config, User, "Poll", Options_Text, End_Seconds);
      Create : constant Dasyure_JSON.Value := Msg_Create (User, Question);
      ID : constant String := Object_ID (Question);
   begin
      return ID /= ""
        and then Dasyure_Storage.Enqueue_Message (User, Create)
        and then Dasyure_Storage.Enqueue_Close_Question
          (User, ID, Integer (End_Seconds))
        and then
          (Dasyure_Storage.Object_Exists (Config, ID)
           or else Dasyure_Storage.Add_Object (Config, ID, Question));
   end Question_Command;

   function Note_Command
     (Config       : Dasyure_Server_Config.Server_Config;
      User         : Dasyure_Storage.User;
      Content      : String;
      Scope        : String := "public";
      In_Reply_To  : String := "";
      Published    : String := "";
      Lang         : String := "";
      Attachments  : String := "";
      Content_Warning : String := "") return Boolean
   is
      Note : Dasyure_JSON.Value :=
        Msg_Note
          (Config,
           User,
           Content,
           Scope,
           In_Reply_To,
           Published,
           Lang,
           Attachments);
      ID : constant String := Object_ID (Note);
   begin
      if Content = "" or else ID = "" then
         return False;
      end if;

      if Content_Warning /= "" then
         Set_Content_Warning (Note, Content_Warning);
      end if;

      if Published /= "" then
         return Dasyure_Storage.Schedule_Object (Config, User, ID, Note);
      end if;

      return (Dasyure_Storage.Object_Exists (Config, ID)
              or else Dasyure_Storage.Add_Object (Config, ID, Note))
        and then Enqueue_Note_Activity (Config, User, Note, "Create")
        and then Dasyure_Storage.Enqueue_Webmention (Config, Note);
   end Note_Command;

   function Feed_Note_Command
     (Config      : Dasyure_Server_Config.Server_Config;
      User        : Dasyure_Storage.User;
      Content     : String;
      Article     : String;
      Published   : String;
      Lang        : String;
      Attachments : String;
      Sensitive   : Boolean;
      ID          : out Dasyure_Storage.Text) return Boolean
   is
      Note : Dasyure_JSON.Value :=
        Msg_Note
          (Config, User, Content, "public", "", "", Lang, Attachments);
      Note_ID : constant String := Object_ID (Note);
   begin
      ID := Ada.Strings.Unbounded.Null_Unbounded_String;
      if Content = "" or else Note_ID = "" then
         return False;
      end if;
      if Article /= "" then
         Dasyure_JSON.Set_Field (Note, "url", Article);
      end if;
      if Published /= "" then
         Dasyure_JSON.Set_Field (Note, "published", Published);
      end if;
      if Sensitive then
         Set_Content_Warning (Note, "NSFW");
      end if;
      if (Dasyure_Storage.Object_Exists (Config, Note_ID)
          or else Dasyure_Storage.Add_Object (Config, Note_ID, Note))
        and then Enqueue_Note_Activity (Config, User, Note, "Create")
      then
         ID := Ada.Strings.Unbounded.To_Unbounded_String (Note_ID);
         return True;
      end if;
      return False;
   end Feed_Note_Command;

   function Recipients_Contain
     (Config  : Dasyure_Server_Config.Server_Config;
      Message : Dasyure_JSON.Value;
      User    : Dasyure_Storage.User) return Boolean
   is
      Actor     : constant String := To_String (User.Actor);
      Actor_Alt : constant String := To_String (User.Actor_Alt);

      function Contains_User
        (Value : Dasyure_JSON.Value) return Boolean
      is
         use Dasyure_JSON;
      begin
         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            declare
               Recipient : constant String := String'(Dasyure_JSON.Get (Value));
            begin
               return Recipient = Actor
                 or else Recipient = Actor_Alt
                 or else Dasyure_Webfinger_Aliases.Recipient_Is_User_Alias
                   (User, Recipient);
            end;
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
            declare
               Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
            begin
               for Index in 1 .. Length (Items) loop
                  if Contains_User (Get (Items, Index)) then
                     return True;
                  end if;
               end loop;
            end;
         end if;
         return False;
      end Contains_User;
   begin
      pragma Unreferenced (Config);
      return Contains_User (Object_Field (Message, "to"))
        or else Contains_User (Object_Field (Message, "cc"));
   end Recipients_Contain;

   function Ping_Targets_User
     (Message : Dasyure_JSON.Value;
      User    : Dasyure_Storage.User) return Boolean
   is
      Dest : constant Dasyure_JSON.Value := Object_Field (Message, "to");
   begin
      if Dasyure_JSON.Kind (Dest) /= Dasyure_JSON.String_Value then
         return False;
      end if;

      declare
         Target : constant String := String'(Dasyure_JSON.Get (Dest));
      begin
         return Target = To_String (User.Actor)
           or else Target = To_String (User.Actor_Alt);
      end;
   end Ping_Targets_User;

   procedure Add_Recipient_Value
     (Result        : in out String_Vectors.Vector;
      User          : Dasyure_Storage.User;
      Value         : Dasyure_JSON.Value;
      Expand_Public : Boolean)
   is
      use Dasyure_JSON;
      Followers_URL : constant String := To_String (User.Actor) & "/followers";
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
         declare
            Recipient : constant String := String'(Dasyure_JSON.Get (Value));
         begin
            if Expand_Public
              and then (Dasyure_Addressing.Is_Public_Name (Recipient)
                        or else Recipient = Followers_URL)
            then
               declare
                  Followers : constant String_Vectors.Vector :=
                    Follower_List (User);
               begin
                  for Actor of Followers loop
                     Add_Unique (Result, Actor);
                  end loop;
               end;
            else
               Add_Unique (Result, Recipient);
            end if;
         end;
      elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
         declare
            Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
         begin
            for Index in 1 .. Length (Arr) loop
               Add_Recipient_Value
                 (Result, User, Get (Arr, Index), Expand_Public);
            end loop;
         end;
      end if;
   end Add_Recipient_Value;

   function Recipient_List
     (User          : Dasyure_Storage.User;
      Message       : Dasyure_JSON.Value;
      Expand_Public : Boolean) return String_Vectors.Vector
   is
      Result : String_Vectors.Vector;
   begin
      Add_Recipient_Value
        (Result, User, Object_Field (Message, "to"), Expand_Public);
      Add_Recipient_Value
        (Result, User, Object_Field (Message, "cc"), Expand_Public);
      return Result;
   end Recipient_List;

   --  Who a post of User's goes to, and nobody else: those it is
   --  addressed to -- the groups it is sent to, the actors it mentions or
   --  answers --, its followers when it is to the public or to them, and
   --  when it is to the public the accounts User follows too.  A group
   --  User follows is reached only when the post is sent to it, as any
   --  group.  Several on one server still share its one shared inbox.
   function Fanout_Recipients
     (Config  : Dasyure_Server_Config.Server_Config;
      User    : Dasyure_Storage.User;
      Message : Dasyure_JSON.Value) return String_Vectors.Vector
   is
      Result : String_Vectors.Vector := Recipient_List (User, Message, True);
   begin
      if Is_Public (Message) then
         for Actor of Following_Actor_List (User) loop
            declare
               Stored : Dasyure_JSON.Value;
            begin
               if not (Dasyure_Storage.Get_Object (Config, Actor, Stored)
                       and then String_Field (Stored, "type") = "Group")
               then
                  Add_Unique (Result, Actor);
               end if;
            end;
         end loop;
      end if;
      return Result;
   end Fanout_Recipients;

   function Delivery_Recipients
     (Config  : Dasyure_Server_Config.Server_Config;
      User    : Dasyure_Storage.User;
      Message : Dasyure_JSON.Value) return Dasyure_JSON.Value is
     (String_Array (Fanout_Recipients (Config, User, Message)));

   function Is_Local_URL
     (Config : Dasyure_Server_Config.Server_Config;
      Value  : String) return Boolean
   is
      Baseurl : constant String := To_String (Config.Baseurl);
   begin
      return Value'Length >= Baseurl'Length
        and then Value (Value'First .. Value'First + Baseurl'Length - 1)
          = Baseurl;
   end Is_Local_URL;

   function Is_Message_Mine
     (User  : Dasyure_Storage.User;
      Value : String) return Boolean
   is
      Prefix : constant String := To_String (User.Actor) & "/";
   begin
      return Value'Length >= Prefix'Length
        and then Value (Value'First .. Value'First + Prefix'Length - 1)
          = Prefix;
   end Is_Message_Mine;

   function Publish_User_Projection
     (Config           : Dasyure_Server_Config.Server_Config;
      Target_User      : Dasyure_Storage.User;
      Timeline         : Dasyure_Local_Delivery.Timeline_Kind;
      Entry_ID         : String;
      Object_ID_Value  : String;
      Projection       : Dasyure_JSON.Value;
      Projection_Type  : Dasyure_Local_Delivery.Projection_Kind;
      Parent_Job_ID    : String;
      Parent_Order_Key : String) return Boolean
   is
   begin
      if Entry_ID = "" or else Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value
      then
         return False;
      end if;
      return Dasyure_Queue_Publisher.Publish_Local_Delivery
        (Base            => To_String (Config.Basedir),
         UID             => To_String (Target_User.UID),
         Parent_Job_ID   => Parent_Job_ID,
         Timeline        => Timeline,
         Operation       => Dasyure_Local_Delivery.Upsert_Operation,
         Entry_Key       => Parent_Order_Key,
         Mutation_Key    => Parent_Order_Key,
         Entry_ID        => Entry_ID,
         Object_ID       => Object_ID_Value,
         Revision        => Dasyure_Status_Projection.Revision (Projection),
         Projection_Type => Projection_Type,
         Projection      => Projection);
   end Publish_User_Projection;

   function Is_Message_For_User
     (Config  : Dasyure_Server_Config.Server_Config;
      User    : Dasyure_Storage.User;
      Message : Dasyure_JSON.Value) return Boolean;

   function Process_User_Message
     (Config  : Dasyure_Server_Config.Server_Config;
      User    : Dasyure_Storage.User;
      Message : Dasyure_JSON.Value;
      Parent_Job_ID : String;
      Parent_Order_Key : String;
      Trusted_Internal_Evidence : Boolean) return Boolean
   is separate;

   --  The arrival of the Taken-th entry one job puts in a timeline: a
   --  timeline holds one entry per arrival, so a job that brings several
   --  gives each its own, Taken microseconds before its own, the first
   --  taken -- the newest of a collection -- the latest.
   function Item_Order_Key
     (Parent_Order_Key : String;
      Taken            : Natural) return String
   is
      use Dasyure_Spool_Helpers;
      Parent : constant V2_Queue_ID_Metadata :=
        Parse_V2_Queue_ID (Parent_Order_Key);
   begin
      if not Parent.Valid or else Parent.Timestamp_Us < Long_Long_Integer (Taken)
      then
         return Parent_Order_Key;
      end if;
      return V2_Queue_ID
        (Parent.Timestamp_Us - Long_Long_Integer (Taken), Parent.Sequence);
   end Item_Order_Key;

   function Collect_Outbox
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Actor  : String;
      Parent_Job_ID : String;
      Parent_Order_Key : String) return Boolean
   is
      use Dasyure_JSON;
      Actor_Object : Dasyure_JSON.Value;
      Outbox       : Dasyure_JSON.Value;
      Status       : Integer;
      Max_Posts    : Natural := 4;
      Taken        : Natural := 0;
      Complete     : Boolean := True;

      --  Value is the item as the outbox has it; a link was fetched
      --  already, into Fetched with its Fetch_Status.
      procedure Collect_Item
        (Value        : Dasyure_JSON.Value;
         Fetched      : Dasyure_JSON.Value;
         Fetch_Status : Integer)
      is
         Post : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      begin
         if Max_Posts = 0 then
            return;
         end if;

         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            if Fetch_Status < 200 or else Fetch_Status > 299 then
               return;
            end if;
            Post := Fetched;
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
            Post := Value;
         else
            return;
         end if;

         if String_Field (Post, "type") /= "Create"
           or else String_Field (Post, "actor") /= Actor
           or else not Is_Message_For_User (Config, User, Post)
         then
            return;
         end if;

         declare
            Object : constant Dasyure_JSON.Value := Object_Field (Post, "object");
            Kind   : constant String := String_Field (Object, "type");
            ID     : constant String := String_Field (Object, "id");
            Atto   : constant String := Attributed_To (Object);
         begin
            if Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value
              or else not Dasyure_ActivityPub_Helpers.Is_Post_Type
                (Kind)
              or else ID = ""
              or else Atto = ""
              --  An outbox gives its own server's posts, by its people.
              or else not Dasyure_Inbound_Signature_Helpers.Same_Origin
                (ID, Actor)
              or else not Dasyure_Delete_Evidence.Owner_Speaks_For (Object)
            then
               return;
            end if;

            declare
               Existing : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
               Evidence : Dasyure_Delete_Evidence.Evidence_State;
               Action : Dasyure_Delete_Evidence_Helpers.Upsert_Action;
               Canonical : Dasyure_JSON.Value := Object;
            begin
               Dasyure_Delete_Evidence.Probe
                 (Config, ID, Existing, Evidence);
               Action := Dasyure_Delete_Evidence_Helpers.Decide_Upsert
                 (Evidence, Is_Create => True);

               if Action = Dasyure_Delete_Evidence_Helpers.Retry_Upsert then
                  Complete := False;
                  return;
               elsif Action =
                 Dasyure_Delete_Evidence_Helpers.Reject_Upsert
               then
                  --  Durable Tombstone evidence is authoritative.  A stale
                  --  remote outbox page must not resurrect deleted content.
                  return;
              elsif Evidence = Dasyure_Delete_Evidence.Evidence_Live then
                  Canonical := Existing;
               elsif not Dasyure_Storage.Add_Object
                 (Config, ID, Canonical)
               then
                  Complete := False;
                  return;
               end if;

               if not Dasyure_ActivityPub_Helpers.Is_Post_Type
                 (Object_Type (Canonical))
                 or else Dasyure_Delete_Evidence.Owner_Of (Canonical) /= Actor
               then
                  return;
               end if;

               declare
                  Projection : constant Dasyure_JSON.Value :=
                    Dasyure_Status_Projection.Timeline.For_Timeline
                      (Config, User, Canonical);
               begin
                  --  A post somebody wrote in a community is the
                  --  community's, not Home's.
                  if Dasyure_Groups.Federation.Community_Of
                    (Dasyure_Group_Port.For_Reader (Config, User),
                     Canonical) /= ""
                  then
                     null;
                  elsif Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value
                    or else not Publish_User_Projection
                      (Config, User, Dasyure_Local_Delivery.Home_Timeline,
                       ID, ID, Projection,
                       Dasyure_Local_Delivery.Status_Projection,
                       Parent_Job_ID, Item_Order_Key (Parent_Order_Key, Taken))
                  then
                     Complete := False;
                  end if;
               end;
            end;

            Max_Posts := Max_Posts - 1;
            Taken := Taken + 1;
         end;
      end Collect_Item;

      --  A community's outbox is not its own words but the threads it
      --  relayed: Announces of a Create of a Page, by Lemmy's account.
      --  Each is read by the rule the inbox uses -- taken as it came when
      --  it lives on the community's server, fetched from where it lives
      --  otherwise -- and a thread opener goes to the groups timeline.
      procedure Collect_Group_Item (Value : Dasyure_JSON.Value) is
         Content   : Dasyure_JSON.Value;
         Canonical : Ada.Strings.Unbounded.Unbounded_String;
         Result    : Dasyure_Groups.Federation.Embedded_Group_Result;
         Post      : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      begin
         if Max_Posts = 0
           or else Dasyure_JSON.Kind (Value) /= Dasyure_JSON.Object_Value
           or else String_Field (Value, "type") /= "Announce"
           or else String_Field (Value, "actor") /= Actor
         then
            return;
         end if;
         Dasyure_Groups.Federation.Resolve_Embedded_Announce
           (Dasyure_Group_Port.For_Reader (Config, User), Actor,
            Object_Field (Value, "object"), Content, Canonical, Result);
         case Result is
            when Dasyure_Groups.Federation.Embedded_Validated =>
               Post := Content;
            when Dasyure_Groups.Federation.Embedded_Fetch_Origin =>
               if Dasyure_S2S_HTTP.ActivityPub_Request
                    (Config, User, To_String (Canonical), Post)
                  not in 200 .. 299
               then
                  return;
               end if;
               if String_Field (Post, "type") = "Create" then
                  Post := Object_Field (Post, "object");
               end if;
               --  The origin answers for that id and no other.
               if String_Field (Post, "id") /= To_String (Canonical) then
                  return;
               end if;
            when Dasyure_Groups.Federation.Embedded_Store_Failed =>
               Complete := False;
               return;
            when others =>
               return;
         end case;

         declare
            ID : constant String := String_Field (Post, "id");
            Existing : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
            Evidence : Dasyure_Delete_Evidence.Evidence_State;
            Canonical_Post : Dasyure_JSON.Value := Post;
         begin
            if ID = ""
              or else In_Reply_To (Post) /= ""
              or else not Dasyure_Delete_Evidence.Owner_Speaks_For (Post)
              or else not Dasyure_ActivityPub_Helpers.Is_Post_Type
                (String_Field (Post, "type"))
            then
               return;
            end if;
            Dasyure_Delete_Evidence.Probe (Config, ID, Existing, Evidence);
            case Dasyure_Delete_Evidence_Helpers.Decide_Upsert
                   (Evidence, Is_Create => True)
            is
               when Dasyure_Delete_Evidence_Helpers.Retry_Upsert =>
                  Complete := False;
                  return;
               when Dasyure_Delete_Evidence_Helpers.Reject_Upsert =>
                  return;
               when others =>
                  null;
            end case;
            if Evidence = Dasyure_Delete_Evidence.Evidence_Live then
               Canonical_Post := Existing;
            elsif not Dasyure_Storage.Add_Object (Config, ID, Canonical_Post)
            then
               Complete := False;
               return;
            end if;
            declare
               Projection : constant Dasyure_JSON.Value :=
                 Dasyure_Status_Projection.Timeline.For_Timeline
                   (Config, User, Canonical_Post, Actor);
            begin
               if Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value
                 or else not Publish_User_Projection
                   (Config, User, Dasyure_Local_Delivery.Groups_Timeline,
                    ID, ID, Projection,
                    Dasyure_Local_Delivery.Status_Projection,
                    Parent_Job_ID, Item_Order_Key (Parent_Order_Key, Taken))
               then
                  Complete := False;
               end if;
            end;
            Max_Posts := Max_Posts - 1;
            Taken := Taken + 1;
         end;
      end Collect_Group_Item;

      Is_Group : Boolean := False;
   begin
      if Actor = "" then
         return True;
      end if;

      Status := Dasyure_S2S_HTTP.Actor_Request
        (Config, User, Actor, Actor_Object);
      if Status < 200 or else Status > 299
        or else Dasyure_JSON.Kind (Actor_Object) /= Dasyure_JSON.Object_Value
      then
         Dasyure_Log.Debug_XULF
           (Context => "queue.collect",
            Event   => "actor-fetch-failed",
            Reason  => "collect-outbox-actor-fetch-failed",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 4822,
            Site    => "xulf-26533b34-e2b2-58c7-950b-8f2f34d899be",
            Extra   =>
              Dasyure_Log.Field ("action", "collect-outbox")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("actor", Actor)
              & Dasyure_Log.Field ("status", Status)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "action,uid,actor,status,retry");
         return False;
      end if;
      Is_Group := String_Field (Actor_Object, "type") = "Group";
      if Is_Group then
         --  A community's last threads, not a person's last four posts.
         Max_Posts := 20;
      end if;

      declare
         Outbox_URL : constant String :=
           String_Field (Actor_Object, "outbox");
      begin
         if Outbox_URL = "" then
            return True;
         end if;

         Status := Dasyure_S2S_HTTP.ActivityPub_Request
           (Config, User, Outbox_URL, Outbox);
         if Status < 200 or else Status > 299
           or else Dasyure_JSON.Kind (Outbox) /= Dasyure_JSON.Object_Value
         then
            Dasyure_Log.Debug_XULF
              (Context => "queue.collect",
               Event   => "outbox-fetch-failed",
               Reason  => "collect-outbox-fetch-failed",
               File    => "src/activitypub/dasyure_queue.adb",
               Line    => 4840,
               Site    => "xulf-0a1be1bd-ecaa-5b0e-88b3-9fdf81435f74",
               Extra   =>
                 Dasyure_Log.Field ("action", "collect-outbox")
                 & Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("actor", Actor)
                 & Dasyure_Log.Field ("outbox", Outbox_URL)
                 & Dasyure_Log.Field ("status", Status)
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "action,uid,actor,outbox,status,retry");
            return False;
         end if;
      end;

      if Dasyure_JSON.Kind (Object_Field (Outbox, "orderedItems")) /= Dasyure_JSON.Array_Value then
         declare
            First_URL : constant String := String_Field (Outbox, "first");
         begin
            if First_URL /= "" then
               Status := Dasyure_S2S_HTTP.ActivityPub_Request
                 (Config, User, First_URL, Outbox);
               if Status < 200 or else Status > 299 then
                  return False;
               end if;
            end if;
         end;
      end if;

      declare
         Items : constant Dasyure_JSON.Value := Object_Field (Outbox, "orderedItems");
      begin
         if Dasyure_JSON.Kind (Items) = Dasyure_JSON.Array_Value then
            declare
               Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Items);
               First : Positive := 1;
            begin
               if Is_Group then
                  for Index in 1 .. Length (Arr) loop
                     Collect_Group_Item (Get (Arr, Index));
                     exit when Max_Posts = 0;
                  end loop;
               end if;
               --  A person's items, a window at a time as wide as the
               --  posts still wanted: the links in it are fetched
               --  together, then each item is taken in order.
               while not Is_Group and then Max_Posts > 0
                 and then First <= Length (Arr)
               loop
                  declare
                     Last : constant Positive :=
                       Natural'Min
                         (Length (Arr),
                          First - 1
                          + Natural'Min
                              (Max_Posts, Dasyure_Fetch_Pool.Max_Parallel));
                     Window : constant Natural := Last - First + 1;
                     Links : array (1 .. Window) of Unbounded_String;
                     Fetched : array (1 .. Window) of Dasyure_JSON.Value :=
                       [others => Dasyure_JSON.Create_Null];
                     Fetch_Status : array (1 .. Window) of Integer :=
                       [others => 0];

                     procedure Fetch (Slot : Positive) is
                     begin
                        if Length (Links (Slot)) > 0 then
                           Fetch_Status (Slot) :=
                             Dasyure_S2S_HTTP.ActivityPub_Request
                               (Config, User, To_String (Links (Slot)),
                                Fetched (Slot));
                        end if;
                     end Fetch;
                  begin
                     for Slot in 1 .. Window loop
                        declare
                           Item : constant Dasyure_JSON.Value :=
                             Get (Arr, First + Slot - 1);
                        begin
                           if Dasyure_JSON.Kind (Item) =
                             Dasyure_JSON.String_Value
                           then
                              Links (Slot) := To_Unbounded_String
                                (String'(Dasyure_JSON.Get (Item)));
                           end if;
                        end;
                     end loop;
                     Dasyure_Fetch_Pool.Run_All (Window, Fetch'Access);
                     for Slot in 1 .. Window loop
                        Collect_Item
                          (Get (Arr, First + Slot - 1),
                           Fetched (Slot), Fetch_Status (Slot));
                        exit when Max_Posts = 0;
                     end loop;
                     First := Last + 1;
                  end;
               end loop;
            end;
         end if;
      end;
      return Complete;
   end Collect_Outbox;

   --  ID is a poll of User's, stored here: only a reply to one is a vote.
   function Is_Own_Question
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      Question : Dasyure_JSON.Value;
   begin
      return ID /= ""
        and then Dasyure_Storage.Get_Object (Config, ID, Question)
        and then Object_Type (Question) = "Question"
        and then Attributed_To (Question) = To_String (User.Actor)
        and then Is_Message_Mine (User, ID);
   end Is_Own_Question;

   function Update_Question
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String;
      Parent_Job_ID : String;
      Parent_Order_Key : String) return Boolean
   is
      use Dasyure_JSON;
      Question : Dasyure_JSON.Value;
      Options  : Dasyure_JSON.Value;
      Option_Key : Unbounded_String := To_Unbounded_String ("oneOf");
      New_Options : Dasyure_JSON.Value := Create_Array;
      Voters : String_Vectors.Vector;

      function Deliver_Update return Boolean is
         Update : Dasyure_JSON.Value := Msg_Update (User, Question);
         Stamp : constant String :=
           String_Field (Question, "closed", String_Field (Question, "published"));
         Delivered : Boolean;
      begin
         --  Retry this poll mutation with its original identity and FIFO
         --  position. A later Message child could overtake a queued Delete.
         Dasyure_JSON.Set_Field (Update, "id", ID & "/Update_" & Parent_Order_Key);
         if Stamp /= "" then
            Dasyure_JSON.Set_Field (Update, "published", Stamp);
         else
            Dasyure_JSON.Unset_Field (Update, "published");
         end if;
         Dasyure_JSON.Set_Field (Update, "cc", Object_Field (Question, "cc"));
         Delivered := Process_User_Message
           (Config, User, Update, Parent_Job_ID, Parent_Order_Key, False);
         Dasyure_Log.Debug_XULF
           (Context => "queue.question",
            Event => (if Delivered then "updated" else "deferred"),
            Reason =>
              (if Delivered then "ordered-inline-delivery-complete"
               else "ordered-inline-delivery-failed"),
            File => "src/activitypub/dasyure_queue.adb",
            Line => 1,
            Site => "xulf-1c4e4caf-e0af-4b80-b3f5-f2d4603f27d3",
            Extra => Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("object-id", ID)
              & Dasyure_Log.Field ("parent-id", Parent_Job_ID)
              & Dasyure_Log.Field ("order-key", Parent_Order_Key)
              & Dasyure_Log.Field
                ("retry", (if Delivered then "false" else "true")),
            Required_Fields => "uid,object-id,parent-id,order-key,retry");
         return Delivered;
      end Deliver_Update;

      function Vote_Count (Name : String) return Natural is
         Children : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Object_Children (Config, ID);
         Count : Natural := 0;
      begin
         if Dasyure_JSON.Kind (Children) = Dasyure_JSON.Array_Value then
            declare
               Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Children);
            begin
               for Index in 1 .. Length (Arr) loop
                  declare
                     Child_ID : constant String := Object_ID (Get (Arr, Index));
                     Child : Dasyure_JSON.Value;
                  begin
                     if Child_ID /= ""
                       and then Dasyure_Storage.Get_Object
                         (Config, Child_ID, Child)
                       and then String_Field (Child, "name") = Name
                     then
                        declare
                           Atto : constant String := Attributed_To (Child);
                        begin
                           if Atto /= "" then
                              Count := Count + 1;
                              Add_Unique (Voters, Atto);
                           end if;
                        end;
                     end if;
                  end;
               end loop;
            end;
         end if;

         return Count;
      end Vote_Count;
   begin
      if not Is_Own_Question (Config, User, ID)
        or else not Dasyure_Storage.Get_Object (Config, ID, Question)
      then
         return False;
      end if;

      if String_Field (Question, "closed") /= "" then
         return Deliver_Update;
      end if;

      Options := Object_Field (Question, "oneOf");
      if Dasyure_JSON.Kind (Options) /= Dasyure_JSON.Array_Value then
         Options := Object_Field (Question, "anyOf");
         Option_Key := To_Unbounded_String ("anyOf");
      end if;

      if Dasyure_JSON.Kind (Options) /= Dasyure_JSON.Array_Value then
         return False;
      end if;

      declare
         Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Options);
      begin
         for Index in 1 .. Length (Arr) loop
            declare
               Name : constant String := String_Field (Get (Arr, Index), "name");
            begin
               if Name /= "" then
                  declare
                     Opt : Dasyure_JSON.Value := Create_Object;
                     Replies : Dasyure_JSON.Value := Create_Object;
                  begin
                     Replies := Dasyure_JSON.With_Field (Replies, "type", Dasyure_JSON.Create
                       ("Collection"));
                     Dasyure_JSON.Set_Field (Replies, "totalItems", Vote_Count (Name));
                     Opt := Dasyure_JSON.With_Field (Opt, "type", Dasyure_JSON.Create ("Note"));
                     Dasyure_JSON.Set_Field (Opt, "name", Name);
                     Dasyure_JSON.Set_Field (Opt, "replies", Replies);
                     Append (New_Options, Opt);
                  end;
               end if;
            end;
         end loop;
      end;

      Dasyure_JSON.Set_Field (Question, To_String (Option_Key), New_Options);

      declare
         End_Time : constant String := String_Field (Question, "endTime");
      begin
         if End_Time /= "" and then ISO_UTC_Now >= End_Time then
            Dasyure_JSON.Set_Field (Question, "closed", End_Time);
         end if;
      end;

      Dasyure_JSON.Set_Field (Question, "votersCount", Natural (Voters.Length));
      Dasyure_JSON.Set_Field (Question, "cc", String_Array (Voters));

      if not Dasyure_Storage.Overwrite_Object_Durable
        (Config, ID, Question)
      then
         return False;
      end if;

      return Deliver_Update;
   end Update_Question;

   function Question_Voted_By_User
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      ID     : String) return Boolean
   is
      use Dasyure_JSON;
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
                    and then Attributed_To (Child) = To_String (User.Actor)
                    and then String_Field (Child, "name") /= ""
                  then
                     return True;
                  end if;
               end;
            end loop;
         end;
      end if;

      return False;
   end Question_Voted_By_User;

   function Is_Message_For_User
     (Config  : Dasyure_Server_Config.Server_Config;
      User    : Dasyure_Storage.User;
      Message : Dasyure_JSON.Value) return Boolean
   is
      use type Dasyure_Timeline_Privacy_Helpers
        .Snac_Create_Update_Reason;

      Actor     : constant String := String_Field (Message, "actor");
      Type_Name : constant String := String_Field (Message, "type", "Note");
      Object    : constant Dasyure_JSON.Value :=
        Object_Field (Message, "object");

      function Yes_No (Value : Boolean) return String is
      begin
         return (if Value then "true" else "false");
      end Yes_No;

      function Create_Update_Reason_Label
        (Reason : Dasyure_Timeline_Privacy_Helpers
                    .Snac_Create_Update_Reason) return String
      is
      begin
         case Reason is
            when Dasyure_Timeline_Privacy_Helpers.Snac_Not_For_User =>
               return "not-for-user";
            when Dasyure_Timeline_Privacy_Helpers.Snac_Followed_Actor =>
               return "followed-actor";
            when Dasyure_Timeline_Privacy_Helpers.Snac_Explicit_Recipient =>
               return "explicit-recipient";
            when Dasyure_Timeline_Privacy_Helpers.Snac_Followed_Recipient =>
               return "followed-recipient";
            when Dasyure_Timeline_Privacy_Helpers.Snac_Followers_Collection =>
               return "followers-collection";
            when Dasyure_Timeline_Privacy_Helpers.Snac_Followed_Attribution =>
               return "followed-attribution";
            when Dasyure_Timeline_Privacy_Helpers
              .Snac_Reply_To_Followed_Actor =>
               return "reply-to-followed-actor";
            when Dasyure_Timeline_Privacy_Helpers.Snac_Followed_Hashtag =>
               return "followed-hashtag";
         end case;
      end Create_Update_Reason_Label;
   begin
      if Actor = To_String (User.Actor) then
         return False;
      end if;

      if Type_Name = "Follow" then
         declare
            Target : constant String := Object_ID (Object);
         begin
            return Target = To_String (User.Actor)
              or else Target = To_String (User.Actor_Alt);
         end;
      elsif Matches (Type_Name, "Like|Announce|EmojiReact") then
         declare
            Target : constant String := Object_ID (Object);
            Target_Object : Dasyure_JSON.Value;
            Have_Object : Boolean := False;
         begin
            if Target = "" then
               return False;
            end if;

            if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value then
               Target_Object := Object;
               Have_Object := True;
            elsif Dasyure_Storage.Get_Object (Config, Target, Target_Object)
            then
               Have_Object := True;
            end if;

            if Is_Message_Mine (User, Target) then
               return True;
            end if;

            if Have_Object and then Hashtag_Blocked (User, Target_Object) then
               return False;
            end if;

            if Dasyure_Storage.Is_Following (User, Actor) then
               return True;
            end if;

            if Have_Object and then Hashtag_Followed (User, Target_Object) then
               return True;
            end if;

            return False;
         end;
      elsif Type_Name = "Undo" then
         return Dasyure_Storage.Is_Follower (User, Actor)
           or else Dasyure_Storage.Is_Following (User, Actor);
      elsif Type_Name = "QuoteRequest" then
         return Is_Message_Mine (User, Object_ID (Object));
      elsif Type_Name in "Accept" | "Reject"
        and then Dasyure_Quote_Consent.Asked_Quote (Object) /= ""
      then
         return Is_Message_Mine
           (User, Dasyure_Quote_Consent.Asked_Quote (Object));
      elsif Type_Name = "Accept" then
         return Dasyure_Storage.Is_Following (User, Actor);
      elsif Type_Name = "Ping" then
         return Ping_Targets_User (Message, User);
      elsif Type_Name = "Block" then
         declare
            Target : constant String := Object_ID (Object);
         begin
            return Target = To_String (User.Actor)
              or else Target = To_String (User.Actor_Alt)
              or else Dasyure_Webfinger_Aliases.Recipient_Is_User_Alias
                (User, Target);
         end;
      elsif Type_Name = "Update"
        and then Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
        and then Matches
          (Object_Type (Object), "Person|Service|Application|Group")
        and then String_Field (Object, "id") = Actor
      then
         return Recipients_Contain (Config, Message, User)
           or else Recipients_Contain (Config, Object, User)
           or else Dasyure_Storage.Is_Following (User, Actor);
      elsif Type_Name = "Create" or else Type_Name = "Update" then
         if Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value then
            return False;
         end if;

         declare
            Blocked_Message : constant Boolean := Hashtag_Blocked (User, Object);
            Explicit_Target : constant Boolean :=
              Recipients_Contain (Config, Object, User);
            Public_Message : constant Boolean := Is_Public (Message);
            Recipients     : constant String_Vectors.Vector :=
              Recipient_List (User, Object, False);
            Atto           : constant String := Attributed_To (Object);
            Reply_ID       : constant String :=
              In_Reply_To (Object);
            Actor_Followers : Unbounded_String := Null_Unbounded_String;
            Actor_Followed : constant Boolean :=
              Dasyure_Storage.Is_Following (User, Actor);
            Followed_Recipient : Boolean := False;
            Followers_Collection : Boolean := False;
            Attributed_Followed : constant Boolean :=
              Atto /= "" and then Dasyure_Storage.Is_Following (User, Atto);
            Reply_Actor_Followed : Boolean := False;
            Followed_Tag : constant Boolean := Hashtag_Followed (User, Object);
         begin
            if not Public_Message then
               declare
                  Actor_Object : Dasyure_JSON.Value;
               begin
                  if Dasyure_Storage.Get_Object
                    (Config, Actor, Actor_Object)
                  then
                     Actor_Followers :=
                       To_Unbounded_String
                         (String_Field (Actor_Object, "followers"));
                  end if;
               end;
            end if;

            if Public_Message then
               for Recipient of Recipients loop
                  if not Dasyure_Addressing.Is_Public_Name (Recipient)
                    and then Dasyure_Storage.Is_Following
                      (User, Recipient)
                  then
                     Followed_Recipient := True;
                  end if;
               end loop;
            else
               for Recipient of Recipients loop
                  if To_String (Actor_Followers) /= ""
                    and then Recipient = To_String (Actor_Followers)
                    and then Dasyure_Storage.Is_Following (User, Actor)
                  then
                     Followers_Collection := True;
                  end if;
               end loop;
            end if;

            if Public_Message and then Reply_ID /= "" then
               declare
                  Replied : Dasyure_JSON.Value;
               begin
                  if Dasyure_Storage.Get_Object
                    (Config, Reply_ID, Replied)
                  then
                     declare
                        Reply_Atto : constant String :=
                          Attributed_To (Replied);
                     begin
                        if Reply_Atto /= ""
                          and then Dasyure_Storage.Is_Following
                            (User, Reply_Atto)
                        then
                           Reply_Actor_Followed := True;
                        end if;
                     end;
                  end if;
               end;
            end if;

            declare
               Reason : constant Dasyure_Timeline_Privacy_Helpers
                 .Snac_Create_Update_Reason :=
                   Dasyure_Timeline_Privacy_Helpers
                     .Snac_Create_Update_Delivery_Reason
                       (False,
                        Blocked_Message,
                        Public_Message,
                        Actor_Followed,
                        Explicit_Target,
                        Followed_Recipient,
                        Followers_Collection,
                        Attributed_Followed,
                        Reply_Actor_Followed,
                        Followed_Tag);
            begin
               Dasyure_Log.Debug_XULF
                 (Context => "queue.privacy",
                  Event   => "decision",
                  Reason  => Create_Update_Reason_Label (Reason),
                  File    => "src/activitypub/dasyure_queue.adb",
                  Line    => 6354,
                  Site    => "xulf-63f9e690-b479-4f09-a3f8-8315da8d8a8f",
                  Extra   =>
                    Dasyure_Log.Field ("action", "snac-is-msg-for-me")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("actor", Actor)
                    & Dasyure_Log.Field ("activity-type", Type_Name)
                    & Dasyure_Log.Field ("activity-id", Object_ID (Message))
                    & Dasyure_Log.Field ("object-id", Object_ID (Object))
                    & Dasyure_Log.Field ("object-type", Object_Type (Object))
                    & Dasyure_Log.Field
                      ("public-message", Yes_No (Public_Message))
                    & Dasyure_Log.Field
                      ("blocked-hashtag", Yes_No (Blocked_Message))
                    & Dasyure_Log.Field
                      ("actor-followed", Yes_No (Actor_Followed))
                    & Dasyure_Log.Field
                      ("explicit-recipient", Yes_No (Explicit_Target))
                    & Dasyure_Log.Field
                      ("followed-recipient", Yes_No (Followed_Recipient))
                    & Dasyure_Log.Field
                      ("followers-collection", Yes_No (Followers_Collection))
                    & Dasyure_Log.Field
                      ("attributed-followed", Yes_No (Attributed_Followed))
                    & Dasyure_Log.Field
                      ("reply-actor-followed", Yes_No (Reply_Actor_Followed))
                    & Dasyure_Log.Field
                      ("followed-hashtag", Yes_No (Followed_Tag))
                    & Dasyure_Log.Field
                      ("accepted",
                       Yes_No
                         (Reason /= Dasyure_Timeline_Privacy_Helpers
                                      .Snac_Not_For_User))
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,actor,activity-type,activity-id,object-id,"
                    & "object-type,public-message,blocked-hashtag,"
                    & "actor-followed,explicit-recipient,followed-recipient,"
                    & "followers-collection,attributed-followed,"
                    & "reply-actor-followed,followed-hashtag,accepted,retry");

               return Reason /= Dasyure_Timeline_Privacy_Helpers
                                   .Snac_Not_For_User;
            end;
         end;
      end if;

      return True;
   end Is_Message_For_User;

   function Inbound_Preflight
     (Config  : Dasyure_Server_Config.Server_Config;
      Message : Dasyure_JSON.Value;
      Target_UID : String := "") return Inbound_Preflight_Result
   is
      use Dasyure_JSON;
      Activity_Name : constant String := String_Field (Message, "type");
      Activity : constant
        Dasyure_Inbound_Disposition_Helpers.Activity_Class :=
          Dasyure_Inbound_Disposition_Helpers.Classify_Activity
            (Activity_Name);
      Actor : constant String := String_Field (Message, "actor");
      Object : constant Dasyure_JSON.Value := Object_Field (Message, "object");
      Audience : constant
        Dasyure_Inbound_Disposition_Helpers.Audience_Class :=
          Inbound_Audience (Message, Object, Actor);
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Search : Dasyure_FS.Search_Type;
      Ent : Ada.Directories.Directory_Entry_Type;
      Search_Open : Boolean := False;

      function Allowed_For_User
        (Local_User : Dasyure_Storage.User) return Boolean
      is
         Relevant : constant Boolean :=
           Is_Message_For_User (Config, Local_User, Message);
         Explicit_Target : constant Boolean :=
           Recipients_Contain (Config, Message, Local_User)
           or else Recipients_Contain (Config, Object, Local_User);
         Alias_Targeted : constant Boolean :=
           Dasyure_Webfinger_Aliases.Activity_Targets_User_Alias
             (Local_User, Message);
         Plan : constant
           Dasyure_Inbound_Disposition_Helpers.Disposition_Plan :=
             Dasyure_Inbound_Disposition_Helpers.Decide
               ((Stage => Dasyure_Inbound_Disposition_Helpers
                            .User_S2S_Routing,
                 Authority => Dasyure_Inbound_Disposition_Helpers
                   .Canonical_Authority,
                 Activity => Activity,
                 Structurally_Valid =>
                   Dasyure_JSON.Kind (Message) = Dasyure_JSON.Object_Value and then Actor /= "",
                 Already_Processed => False,
                 Audience => Audience,
                 Targets_Local_Alias => Alias_Targeted,
                 --  Preflight proves that a durable worker has somewhere to
                 --  examine the signed Activity.  Full semantic relevance
                 --  (including actor/attributedTo agreement) remains the
                 --  worker's job: malformed but explicitly addressed input
                 --  is accepted into the spool and then safely discarded.
                 Relevant_To_Local_User => Relevant or else Explicit_Target,
                 Explicit_Local_Citation => Explicit_Target,
                 Manually_Nuked_Instance => False,
                 --  Nothing is refused at the door: the rows decide
                 --  after validation.
                 Automatically_Nuked => False,
                 Serious_Activity => False,
                 Opaque_Signal_Allowed => True,
                 Has_Parent => In_Reply_To (Object) /= ""));
      begin
         return Plan.Outcome = Dasyure_Inbound_Disposition_Helpers.Dispatch;
      end Allowed_For_User;
   begin
      if Dasyure_JSON.Kind (Message) /= Dasyure_JSON.Object_Value
        or else Actor = ""
        or else Activity =
          Dasyure_Inbound_Disposition_Helpers.Unknown_Activity
      then
         return Inbound_Reject;
      end if;

      --  Public content mutations may have Federated as their destination even
      --  when it is irrelevant to every local Home.  Make that decision with
      --  the same total helper used by the durable worker.  Opaque reblogs may
      --  still pass through the followed-Group exception below.
      declare
         Parent_ID : constant String := In_Reply_To (Object);
         Alias_Targeted : constant Boolean :=
           Dasyure_Webfinger_Aliases.Activity_Targets_Configured_Alias
             (Config, Message);
         Plan : constant
           Dasyure_Inbound_Disposition_Helpers.Disposition_Plan :=
             Dasyure_Inbound_Disposition_Helpers.Decide
               ((Stage => Dasyure_Inbound_Disposition_Helpers
                            .Global_S2S_Routing,
                 Authority => Dasyure_Inbound_Disposition_Helpers
                   .Canonical_Authority,
                 Activity => Activity,
                 Structurally_Valid => True,
                 Already_Processed => False,
                 Audience => Audience,
                 Targets_Local_Alias => Alias_Targeted,
                 Relevant_To_Local_User => False,
                 Explicit_Local_Citation => False,
                 Manually_Nuked_Instance => False,
                 --  Nothing is refused at the door: the rows decide
                 --  after validation.
                 Automatically_Nuked => False,
                 Serious_Activity => False,
                 Opaque_Signal_Allowed => True,
                 Has_Parent => Parent_ID /= ""));
      begin
         if Plan.Outcome = Dasyure_Inbound_Disposition_Helpers.Dispatch
           and then Plan.Federated
         then
            return Inbound_Accept;
         end if;
      end;

      if Target_UID /= "" then
         declare
            Target_User : Dasyure_Storage.User;
         begin
            return
              (if Dasyure_Storage.Open_User
                    (Config, Target_UID, Target_User)
                 and then Allowed_For_User (Target_User)
               then Inbound_Accept
               else Inbound_Reject);
         end;
      end if;

      if not Dasyure_FS.Exists (User_Root) then
         return Inbound_Reject;
      end if;

      Dasyure_FS.Start_Search
        (Search, User_Root, "",
         [Ada.Directories.Directory => True, others => False]);
      Search_Open := True;
      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);
         declare
            UID : constant String := Ada.Directories.Simple_Name (Ent);
            Local_User : Dasyure_Storage.User;
         begin
            if UID /= "." and then UID /= ".."
              and then Dasyure_Storage.Open_User (Config, UID, Local_User)
              and then Allowed_For_User (Local_User)
            then
               Dasyure_FS.End_Search (Search);
               return Inbound_Accept;
            end if;
         end;
      end loop;
      Dasyure_FS.End_Search (Search);
      return Inbound_Reject;
   exception
      when others =>
         if Search_Open then
            Dasyure_FS.End_Search (Search);
         end if;
         return Inbound_Transient;
   end Inbound_Preflight;

   type Input_Result is
     (Fatal_Error, Transient_Error, Processed, Propagate_To_Users);

   function Result_Label (Result : Input_Result) return String is
   begin
      case Result is
         when Fatal_Error =>
            return "dropped";
         when Transient_Error =>
            return "retry";
         when Processed =>
            return "processed";
         when Propagate_To_Users =>
            return "propagate_to_users";
      end case;
   end Result_Label;

   function Result_Action (Result : Input_Result) return String is
   begin
      case Result is
         when Fatal_Error =>
            return "drop";
         when Transient_Error =>
            return "retry";
         when Processed =>
            return "processed";
         when Propagate_To_Users =>
            return "propagate";
      end case;
   end Result_Action;

   function Result_Retry (Result : Input_Result) return String is
   begin
      case Result is
         when Transient_Error =>
            return "true";
         when Fatal_Error | Processed | Propagate_To_Users =>
            return "false";
      end case;
   end Result_Retry;

   function Status_Image (Status : Integer) return String is
   begin
      return Ada.Strings.Fixed.Trim
        (Integer'Image (Status), Ada.Strings.Left);
   end Status_Image;

   function Process_Input_Message
     (Config  : Dasyure_Server_Config.Server_Config;
      Has_User : Boolean;
      User    : Dasyure_Storage.User;
      Request : Dasyure_JSON.Value;
      Message : Dasyure_JSON.Value;
      Verified_Key_ID : String := "";
      Parent_Job_ID : String;
      Parent_Order_Key : String) return Input_Result
   is separate;



   package Purge_ID_Vectors is new Ada.Containers.Indefinite_Vectors
     (Positive, String);

   function Purge_Key return String is
     (Ada.Strings.Fixed.Trim
        (Long_Long_Integer'Image
           (Long_Long_Integer
              (Dasyure_Durable_Spool.V2.Current_Unix_Microseconds)),
         Ada.Strings.Both)
      & "-000");

   --  Matches says yes to Status or to a post it carries: its boost, its
   --  notification's post, its quote, and theirs in turn.  Four levels
   --  hold any real nesting (a notification of a boost of a quote).
   function Carries
     (Status  : Dasyure_JSON.Value;
      Matches : not null access function
        (Status : Dasyure_JSON.Value) return Boolean;
      Depth   : Natural := 4) return Boolean
   is
      use Dasyure_JSON;
   begin
      return Kind (Status) = Object_Value
        and then
          (Matches (Status)
           or else
             (Depth > 0
              and then
                (Carries (Object_Field (Status, "reblog"), Matches, Depth - 1)
                 or else Carries
                   (Object_Field (Status, "status"), Matches, Depth - 1)
                 or else Carries
                   (Object_Field (Object_Field (Status, "quote"),
                                  "quoted_status"), Matches, Depth - 1))));
   end Carries;

   --  Every live copy, in every user's timelines and the federated one,
   --  whose projection Holds says yes to leaves its timeline, a delete
   --  each, the way a Delete takes a copy out.  Needle, when not "", is
   --  text such a copy must hold, so the others are not parsed.
   function Sweep_Copies
     (Config  : Dasyure_Server_Config.Server_Config;
      Holds   : not null access function
        (Projection : Dasyure_JSON.Value) return Boolean;
      Needle  : String;
      Job     : String;
      Removed : out Natural;
      Only    : String := "") return Boolean
   is
      use Dasyure_JSON;
      use type Dasyure_Local_Delivery.Timeline_Kind;
      All_OK : Boolean := True;

      procedure Sweep
        (Target   : Dasyure_Local_Delivery.Delivery_Target;
         UID      : String;
         Timeline : Dasyure_Local_Delivery.Timeline_Kind)
      is
         Found    : Value;
         Complete : Boolean;
      begin
         Dasyure_Local_Delivery.Copies_Where
           (Target, Holds, Found, Complete, Needle);
         if not Complete then
            All_OK := False;
         end if;
         for Index in 1 .. Length (Found) loop
            declare
               One : constant Value := Get (Found, Index);
            begin
               if Dasyure_Queue_Publisher.Publish_Local_Delivery
                 (Base            => To_String (Config.Basedir),
                  UID             => UID,
                  Parent_Job_ID   =>
                    Job & "-" & GNAT.MD5.Digest (String_Field (One, "entry_id")),
                  Timeline        => Timeline,
                  Operation       => Dasyure_Local_Delivery.Delete_Operation,
                  Entry_Key       => String_Field (One, "entry_key"),
                  Mutation_Key    => Purge_Key,
                  Entry_ID        => String_Field (One, "entry_id"),
                  Object_ID       => String_Field (One, "object_id"),
                  Revision        => "",
                  Projection_Type =>
                    (if String_Field (One, "projection_kind") = "notification"
                     then Dasyure_Local_Delivery.Notification_Projection
                     else Dasyure_Local_Delivery.Status_Projection),
                  Projection      => Create_Object,
                  Resolution      =>
                    Dasyure_Local_Delivery.Existing_Resolution)
               then
                  Removed := Removed + 1;
               else
                  All_OK := False;
               end if;
            end;
         end loop;
      end Sweep;

      procedure One_User (UID : String) is
         User : Dasyure_Storage.User;
      begin
         if (Only = "" or else UID = Only)
           and then Dasyure_Storage.Open_User (Config, UID, User)
         then
            for Timeline in Dasyure_Local_Delivery.Timeline_Kind loop
               if Timeline /= Dasyure_Local_Delivery.Federated_Timeline then
                  Sweep (Dasyure_Local_Delivery.User_Target (User, Timeline),
                         UID, Timeline);
               end if;
            end loop;
         end if;
      end One_User;
   begin
      Removed := 0;
      Dasyure_Storage.For_Each_Local_User (Config, One_User'Access);
      if Only = "" then
         Sweep (Dasyure_Local_Delivery.Federated_Target (Config), "",
                Dasyure_Local_Delivery.Federated_Timeline);
      end if;
      return All_OK;
   exception
      when others =>
         return False;
   end Sweep_Copies;

   --  A copy whose post is the target's -- its own, a boost of it, a
   --  notification about it, a quote of it -- leaves every timeline it is
   --  in.
   function Purge_Copies
     (Config : Dasyure_Server_Config.Server_Config;
      Item   : Dasyure_Purge.Target) return Boolean
   is
      use Dasyure_JSON;
      All_OK  : Boolean;
      Removed : Natural;

      function Author (Status : Value) return String is
        (String_Field (Object_Field (Status, "account"), "uri"));

      function By_Target (Status : Value) return Boolean is
        (Dasyure_Purge.Covers (Item, Author (Status)));

      function Holds (Projection : Value) return Boolean is
        (Carries (Projection, By_Target'Access));
   begin
      --  A user's own row clears that user's timelines alone; the
      --  instance's and the administrator's clear all of them.
      All_OK := Sweep_Copies
        (Config, Holds'Access, Needle => "", Job => "purge",
         Removed => Removed,
         Only    =>
           (if Dasyure_Purge.For_Everybody (Config, Item) then ""
            else To_String (Item.UID)));
      Dasyure_Log.Info_XULF
        (Context => "purge",
         Event   => "copies-cleared",
         Reason  => "purge-row",
         File    => "src/activitypub/dasyure_queue.adb",
         Line    => 1,
         Extra   =>
           Dasyure_Log.Field ("target", To_String (Item.Name))
           & Dasyure_Log.Field ("copies", Removed)
           & Dasyure_Log.Field ("complete", Boolean'Image (All_OK))
           & Dasyure_Log.Field ("retry", (if All_OK then "false" else "true")),
         Required_Fields => "target,copies,complete,retry");
      return All_OK;
   exception
      when others =>
         return False;
   end Purge_Copies;

   --  Each object of the target becomes a tombstone the way a Delete from
   --  its server makes it, and leaves every timeline the same way; its
   --  actors go last, since the Delete asks for them.
   function Purge_Objects
     (Config : Dasyure_Server_Config.Server_Config;
      Item   : Dasyure_Purge.Target) return Boolean
   is
      Base    : constant String := To_String (Config.Basedir);
      Folder  : constant String := Ada.Directories.Compose (Base, "object");
      Posts   : Purge_ID_Vectors.Vector;
      Authors : Purge_ID_Vectors.Vector;
      Actors  : Purge_ID_Vectors.Vector;
      All_OK  : Boolean := True;
      Deleted : Natural := 0;
      Acting  : Dasyure_Storage.User;
      Has_Acting : Boolean := False;

      --  What kept this run from completing, one line each: the run is
      --  tried again only after its wait (Dasyure_Purge_Backoff).
      procedure Failed (What, Reason : String) is
      begin
         Dasyure_Log.Error_XULF
           (Context => "purge",
            Event   => "object-not-cleared",
            Reason  => Reason,
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("target", To_String (Item.Name))
              & Dasyure_Log.Field ("object", What)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "target,object,retry");
      end Failed;

      procedure Name (Simple : String) is
      begin
         if Simple'Length <= 5
           or else Simple (Simple'Last - 4 .. Simple'Last) /= ".json"
         then
            return;
         end if;
         declare
            Path : constant String := Ada.Directories.Compose (Folder, Simple);
            Readable : Boolean;
         begin
            --  Searched a slice at a time, and read whole only when it
            --  names the target: one read whole of every object left the
            --  largest of them on this task's secondary stack for good.
            if not Dasyure_FS.Contains_Under
              (Base, Path, Dasyure_Purge.Needle (Item), Readable)
            then
               if not Readable then
                  All_OK := False;
                  Failed (Simple, "unreadable");
               end if;
               return;
            end if;
            declare
               Object : constant Dasyure_JSON.Value :=
                 Dasyure_JSON.Read
                   (Dasyure_FS.Read_Raw_File_Under (Base, Path));
               ID     : constant String := String_Field (Object, "id");
               Kind   : constant String := String_Field (Object, "type");
               Author : constant String := Attributed_To (Object);
            begin
               if ID = "" or else Kind = "Tombstone" then
                  null;
               elsif Dasyure_Purge.Covers (Item, ID)
                 and then (Author = "" or else Author = ID)
               then
                  Actors.Append (ID);
               elsif Dasyure_Purge.Covers (Item, Author) then
                  Posts.Append (ID);
                  Authors.Append (Author);
               end if;
            end;
         end;
      exception
         when Error : others =>
            All_OK := False;
            Failed (Simple, "unreadable-" & Ada.Exceptions.Exception_Name (Error));
      end Name;

      procedure First_User (UID : String) is
      begin
         if not Has_Acting then
            Has_Acting := Dasyure_Storage.Open_User (Config, UID, Acting);
         end if;
      end First_User;
   begin
      if Item.Instance then
         Has_Acting := Dasyure_Storage.Open_User
           (Config, To_String (Config.Admin_Account), Acting);
         if not Has_Acting then
            Dasyure_Storage.For_Each_Local_User (Config, First_User'Access);
         end if;
      else
         Has_Acting := Dasyure_Storage.Open_User
           (Config, To_String (Item.UID), Acting);
      end if;
      if not Has_Acting then
         return False;
      end if;

      if not Dasyure_FS.Scan_Names_Under (Folder, Name'Access) then
         All_OK := False;
         Failed (Folder, "object-store-scan-failed");
      end if;

      for Index in Posts.First_Index .. Posts.Last_Index loop
         declare
            ID     : constant String := Posts.Element (Index);
            Author : constant String := Authors.Element (Index);
            Key    : constant String := Purge_Key;
            Message : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
            Stub    : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
            Result  : Input_Result;
            Left    : Dasyure_JSON.Value;
         begin
            --  The Delete asks for the author; one never stored, or
            --  already gone, stands in until its posts are done.
            if not Dasyure_Storage.Object_Exists (Config, Author) then
               Dasyure_JSON.Set_Field (Stub, "id", Author);
               Dasyure_JSON.Set_Field (Stub, "type", "Person");
               if Dasyure_Storage.Overwrite_Object_Durable
                 (Config, Author, Stub)
                 and then not Actors.Contains (Author)
               then
                  Actors.Append (Author);
               end if;
            end if;
            Dasyure_JSON.Set_Field (Message, "type", "Delete");
            Dasyure_JSON.Set_Field (Message, "id", ID & "#purge");
            Dasyure_JSON.Set_Field (Message, "actor", Author);
            Dasyure_JSON.Set_Field (Message, "object", ID);
            Result := Process_Input_Message
              (Config, True, Acting, Dasyure_JSON.Create_Object, Message,
               Verified_Key_ID  => Author,
               Parent_Job_ID    => "purge-" & GNAT.MD5.Digest (ID),
               Parent_Order_Key => Key);
            if Result = Transient_Error then
               All_OK := False;
               Failed (ID, "delete-not-applied");
            end if;
            --  The Delete let it be, or could not be applied: it goes
            --  anyway.  Left to a Delete that refuses it every time, it
            --  was found again at every run and the row never completed;
            --  its copies in the timelines are Purge_Copies'.
            if Dasyure_Storage.Get_Object (Config, ID, Left)
              and then String_Field (Left, "type") /= "Tombstone"
              and then not Dasyure_Storage.Delete_Object (Config, ID)
            then
               All_OK := False;
               Failed (ID, "object-delete-failed");
            end if;
            Deleted := Deleted + 1;
         end;
      end loop;

      for Actor of Actors loop
         if not Dasyure_Storage.Delete_Object (Config, Actor) then
            All_OK := False;
            Failed (Actor, "actor-delete-failed");
         end if;
      end loop;

      Dasyure_Log.Info_XULF
        (Context => "purge",
         Event   => "objects-cleared",
         Reason  => "purge-row",
         File    => "src/activitypub/dasyure_queue.adb",
         Line    => 1,
         Extra   =>
           Dasyure_Log.Field ("target", To_String (Item.Name))
           & Dasyure_Log.Field ("posts", Deleted)
           & Dasyure_Log.Field ("actors", Natural (Actors.Length))
           & Dasyure_Log.Field ("complete", Boolean'Image (All_OK))
           & Dasyure_Log.Field ("retry", (if All_OK then "false" else "true")),
         Required_Fields => "target,posts,actors,complete,retry");
      return All_OK;
   end Purge_Objects;

   function Erase_Post
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Admin  : String) return Erase_Result
   is
      use Dasyure_JSON;
      Result  : Erase_Result;
      All_OK  : Boolean := True;
      Stored  : Value;
      Has_Stored : Boolean := False;
      Author_Text : Unbounded_String;
      Kind_Text   : Unbounded_String;

      procedure Failed (Step, Reason : String) is
      begin
         All_OK := False;
         Dasyure_Log.Error_XULF
           (Context => "erase",
            Event   => "step-failed",
            Reason  => Reason,
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("object-id", ID)
              & Dasyure_Log.Field ("step", Step)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "object-id,step,retry");
      end Failed;

      function Is_It (Status : Value) return Boolean is
        (String_Field (Status, "uri") = ID);

      function Holds (Projection : Value) return Boolean is
        (Carries (Projection, Is_It'Access));

      procedure One_User (UID : String) is
         User : Dasyure_Storage.User;
      begin
         if Dasyure_Storage.Open_User (Config, UID, User)
           and then not Dasyure_Storage.Delete_User_Copies (User, ID)
         then
            Failed ("user-copies", "delete-failed-" & UID);
         end if;
      end One_User;
   begin
      Has_Stored := Dasyure_Storage.Get_Object (Config, ID, Stored);
      if Has_Stored then
         Author_Text := To_Unbounded_String (Attributed_To (Stored));
         Kind_Text := To_Unbounded_String (String_Field (Stored, "type"));
      end if;
      declare
         Author : constant String := To_String (Author_Text);
         Kind   : constant String := To_String (Kind_Text);
      begin
         if ID = "" or else Is_Local_URL (Config, ID)
           or else Is_Local_URL (Config, Author)
         then
            Result.Local := True;
            return Result;
         end if;

         --  First the mark, so that nothing writes it again while the rest
         --  is done; without it nothing else is tried.
         if not Dasyure_Storage.Mark_Erased (Config, ID) then
            Failed ("mark", "erased-mark-not-written");
            return Result;
         end if;

         --  A live post leaves the timelines, the notifications and its
         --  parent's replies the way its author's Delete takes it out.
         if Has_Stored and then Kind /= "Tombstone" and then Author /= "" then
            declare
               Acting  : Dasyure_Storage.User;
               Message : Value := Create_Object;
               Stub    : Value := Create_Object;
               Has_Stub : Boolean := False;
               Outcome : Input_Result;
            begin
               if not Dasyure_Storage.Open_User (Config, Admin, Acting) then
                  Failed ("delete", "admin-account-unreadable");
               else
                  --  The Delete asks for the author; one never stored stands
                  --  in until it is done.
                  if not Dasyure_Storage.Object_Exists (Config, Author) then
                     Set_Field (Stub, "id", Author);
                     Set_Field (Stub, "type", "Person");
                     Has_Stub := Dasyure_Storage.Overwrite_Object_Durable
                       (Config, Author, Stub);
                  end if;
                  Set_Field (Message, "type", "Delete");
                  Set_Field (Message, "id", ID & "#erase");
                  Set_Field (Message, "actor", Author);
                  Set_Field (Message, "object", ID);
                  begin
                     Outcome := Process_Input_Message
                       (Config, True, Acting, Create_Object, Message,
                        Verified_Key_ID  => Author,
                        Parent_Job_ID    => "erase-" & GNAT.MD5.Digest (ID),
                        Parent_Order_Key => Purge_Key);
                     if Outcome = Transient_Error then
                        Failed ("delete", "delete-not-applied");
                     end if;
                  exception
                     when Error : others =>
                        Failed ("delete",
                                "exception-" & Ada.Exceptions.Exception_Name (Error));
                  end;
                  --  Only the stand-in written here goes: a real actor
                  --  fetched meanwhile has keys.
                  if Has_Stub
                    and then Dasyure_Storage.Get_Object (Config, Author, Stub)
                    and then Dasyure_JSON.Kind (Object_Field (Stub, "publicKey"))
                      /= Dasyure_JSON.Object_Value
                    and then not Dasyure_Storage.Delete_Object (Config, Author)
                  then
                     Failed ("delete", "author-stand-in-not-removed");
                  end if;
               end if;
            end;
         end if;

         --  Whatever the Delete did, a tombstone with nothing of the post
         --  takes its place.
         declare
            Left    : Value;
            Grave   : Value := Create_Object;
         begin
            if not Dasyure_Storage.Get_Object (Config, ID, Left)
              or else String_Field (Left, "type") /= "Tombstone"
            then
               Set_Field (Grave, "id", ID);
               Set_Field (Grave, "type", "Tombstone");
               if Kind /= "" and then Kind /= "Tombstone" then
                  Set_Field (Grave, "formerType", Kind);
               end if;
               if Author /= "" then
                  Set_Field (Grave, "attributedTo", Author);
               end if;
               Set_Field (Grave, "deleted", ISO_UTC_Now);
               if not Dasyure_Storage.Overwrite_Object_Durable
                 (Config, ID, Grave)
               then
                  Failed ("tombstone", "tombstone-not-written");
               end if;
            end if;
         end;

         if not Dasyure_Storage.Delete_Object_Indexes (Config, ID) then
            Failed ("indexes", "delete-failed");
         end if;

         if not Sweep_Copies
           (Config, Holds'Access, Needle => ID, Job => "erase",
            Removed => Result.Copies)
         then
            Failed ("timelines", "sweep-incomplete");
         end if;

         Dasyure_Storage.For_Each_Local_User (Config, One_User'Access);

         if not Dasyure_Storage.Clear_Ignored
           (Config, Needle => ID,
            Older_Than => Ada.Calendar.Clock + 86_400.0,
            Removed => Result.Ignored)
         then
            Failed ("ignored", "sweep-incomplete");
         end if;

      end;

      Result.Complete := All_OK;
      Dasyure_Log.Info_XULF
        (Context => "erase",
         Event   => "post-erased",
         Reason  => "admin-request",
         File    => "src/activitypub/dasyure_queue.adb",
         Line    => 1,
         Extra   =>
           Dasyure_Log.Field ("object-id", ID)
           & Dasyure_Log.Field ("admin", Admin)
           & Dasyure_Log.Field ("copies", Result.Copies)
           & Dasyure_Log.Field ("ignored", Result.Ignored)
           & Dasyure_Log.Field ("complete", Boolean'Image (All_OK))
           & Dasyure_Log.Field ("retry", (if All_OK then "false" else "true")),
         Required_Fields => "object-id,admin,copies,ignored,complete,retry");
      return Result;
   exception
      when Error : others =>
         Failed ("erase", "exception-" & Ada.Exceptions.Exception_Name (Error));
         Result.Complete := False;
         return Result;
   end Erase_Post;

   procedure Trim_Federated
     (Config : Dasyure_Server_Config.Server_Config)
   is
      use Dasyure_JSON;
      package Key_Vectors is new Ada.Containers.Indefinite_Vectors
        (Positive, String);
      package Key_Sorting is new Key_Vectors.Generic_Sorting ("<");

      Target : constant Dasyure_Local_Delivery.Delivery_Target :=
        Dasyure_Local_Delivery.Federated_Target (Config);
      Found    : Value;
      Complete : Boolean;
      Keys     : Key_Vectors.Vector;
      Removed  : Natural := 0;
      Failed   : Natural := 0;

      function Every (Projection : Value) return Boolean is
        (Kind (Projection) = Object_Value);
   begin
      Dasyure_Local_Delivery.Copies_Where
        (Target, Every'Access, Found, Complete);
      if Length (Found) <= Federated_Keep then
         --  Unreadable copies may hide entries past the 256th: said, not
         --  passed over.
         if not Complete then
            Dasyure_Log.Error_XULF
              (Context => "federated.trim",
               Event   => "incomplete",
               Reason  => "listing-incomplete",
               File    => "src/activitypub/dasyure_queue.adb",
               Line    => 4,
               Extra   =>
                 Dasyure_Log.Field ("listed", Length (Found))
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "listed,retry");
         end if;
         return;
      end if;
      --  Entry keys are the arrival in microseconds, of one width: the
      --  order of the text is the order of arrival.
      for Index in 1 .. Length (Found) loop
         Keys.Append
           (String_Field (Get (Found, Index), "entry_key") & ASCII.NUL
            & Integer'Image (Index));
      end loop;
      Key_Sorting.Sort (Keys);
      for Position in 1 .. Natural (Keys.Length) - Federated_Keep loop
         declare
            Tagged_Key : constant String := Keys.Element (Position);
            Index : constant Positive := Positive'Value
              (Tagged_Key (Ada.Strings.Fixed.Index (Tagged_Key, "" & ASCII.NUL) + 1
                           .. Tagged_Key'Last));
            One : constant Value := Get (Found, Index);
         begin
            if Dasyure_Queue_Publisher.Publish_Local_Delivery
              (Base            => To_String (Config.Basedir),
               UID             => "",
               Parent_Job_ID   =>
                 "federated-trim-" & GNAT.MD5.Digest (String_Field (One, "entry_id")),
               Timeline        => Dasyure_Local_Delivery.Federated_Timeline,
               Operation       => Dasyure_Local_Delivery.Delete_Operation,
               Entry_Key       => String_Field (One, "entry_key"),
               Mutation_Key    => Purge_Key,
               Entry_ID        => String_Field (One, "entry_id"),
               Object_ID       => String_Field (One, "object_id"),
               Revision        => "",
               Projection_Type => Dasyure_Local_Delivery.Status_Projection,
               Projection      => Create_Object,
               Resolution      =>
                 Dasyure_Local_Delivery.Existing_Resolution)
            then
               Removed := Removed + 1;
            else
               Failed := Failed + 1;
            end if;
         end;
      end loop;
      if Failed > 0 or else not Complete then
         Dasyure_Log.Error_XULF
           (Context => "federated.trim",
            Event   => "incomplete",
            Reason  => (if Failed > 0 then "delete-not-queued" else "listing-incomplete"),
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("removed", Removed)
              & Dasyure_Log.Field ("failed", Failed)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "removed,failed,retry");
      else
         Dasyure_Log.Info_XULF
           (Context => "federated.trim",
            Event   => "trimmed",
            Reason  => "kept-newest",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 2,
            Site    => "xulf-324fc891-df65-4cac-8785-fa9ffc11c137",
            Extra   =>
              Dasyure_Log.Field ("removed", Removed)
              & Dasyure_Log.Field ("kept", Federated_Keep),
            Required_Fields => "removed,kept");
      end if;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "federated.trim",
            Event   => "failed",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 3,
            Extra   => Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "retry");
   end Trim_Federated;

   procedure Run_Purges
     (Config  : Dasyure_Server_Config.Server_Config;
      Users   : Boolean;
      Backoff : in out Dasyure_Purge_Backoff.State;
      Now     : Ada.Calendar.Time := Ada.Calendar.Clock)
   is
      Pending : constant Dasyure_Purge.Target_Vectors.Vector :=
        Dasyure_Purge.Targets
          (Config, Pending_Only => True, Admin_Only => not Users);

      --  The row's name in Backoff: its table and its target.
      function Key (Item : Dasyure_Purge.Target) return String is
        (Dasyure_Purge_Backoff.Row_Key
           (Item.Instance, To_String (Item.UID), To_String (Item.Name)));

      function Still_Pending (Name : String) return Boolean is
      begin
         for Item of Pending loop
            if Key (Item) = Name then
               return True;
            end if;
         end loop;
         return False;
      end Still_Pending;
   begin
      --  Every pending row is in the list only when the users' tables
      --  were read too; otherwise a user's row would be forgotten each
      --  minute it is not listed.
      if Users then
         Dasyure_Purge_Backoff.Retain (Backoff, Still_Pending'Access);
      end if;

      for Item of Pending loop
         declare
            Row  : Dasyure_Remote_Policy_Rows.Row;
            Done : Boolean := False;
            Base : constant String :=
              (if Item.Instance then To_String (Config.Basedir)
               else Ada.Directories.Compose
                      (Ada.Directories.Compose
                         (To_String (Config.Basedir), "user"),
                       To_String (Item.UID)));
            Table : constant String :=
              (if Item.Instance
               then Dasyure_Remote_Policy_Rows.Instance_Table (Base)
               else Ada.Directories.Compose (Base, "policy"));
            Wait  : Natural := 0;
         begin
            if not Dasyure_Purge_Backoff.Due (Backoff, Key (Item), Now)
            then
               Dasyure_Log.Debug_XULF
                 (Context => "purge",
                  Event   => "skipped",
                  Reason  => "retry-not-due",
                  File    => "src/activitypub/dasyure_queue.adb",
                  Line    => 1,
                  Site    => "xulf-0b6f3d2e-7c41-4a95-8e1d-5f2c9a7b3e60",
                  Extra   =>
                    Dasyure_Log.Field ("target", To_String (Item.Name))
                    & Dasyure_Log.Field
                        ("instance", Boolean'Image (Item.Instance))
                    & Dasyure_Log.Field
                        ("incomplete-runs",
                         Dasyure_Purge_Backoff.Failures
                           (Backoff, Key (Item)))
                    & Dasyure_Log.Field ("retry", "later"),
                  Required_Fields => "target,instance,incomplete-runs,retry");
            else
               begin
                  --  The stored objects are everybody's: only a row that
                  --  holds for everybody erases them.
                  if (not Dasyure_Purge.For_Everybody (Config, Item)
                      or else Purge_Objects (Config, Item))
                    and then Purge_Copies (Config, Item)
                    and then Dasyure_Remote_Policy_Rows.Find
                      (Base, Table, To_String (Item.Name), Row)
                    and then Row.Purge
                  then
                     Row.Purged := Dasyure_Remote_Policy_Rows.Now_Seconds;
                     Done := Dasyure_Remote_Policy_Rows.Save
                       (Base, Table, Row);
                  end if;
               exception
                  --  Counted as a run that did not complete, so it waits
                  --  like one.
                  when Error : others =>
                     Done := False;
                     Dasyure_Log.Error_XULF
                       (Context => "purge",
                        Event   => "failed",
                        Reason  => "exception",
                        File    => "src/activitypub/dasyure_queue.adb",
                        Line    => 1,
                        Extra   =>
                          Dasyure_Log.Field
                            ("target", To_String (Item.Name))
                          & Dasyure_Log.Field
                              ("exception",
                               Ada.Exceptions.Exception_Name (Error))
                          & Dasyure_Log.Field ("retry", "true"),
                        Required_Fields => "target,exception,retry");
               end;
               if Done then
                  Dasyure_Purge_Backoff.Note_Complete (Backoff, Key (Item));
                  Dasyure_Log.Info_XULF
                    (Context => "purge",
                     Event   => "done",
                     Reason  => "purge-row",
                     File    => "src/activitypub/dasyure_queue.adb",
                     Line    => 1,
                     Extra   =>
                       Dasyure_Log.Field ("target", To_String (Item.Name))
                       & Dasyure_Log.Field
                           ("instance", Boolean'Image (Item.Instance))
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields => "target,instance,retry");
               else
                  Dasyure_Purge_Backoff.Note_Incomplete
                    (Backoff, Key (Item), Now, Wait);
                  Dasyure_Log.Error_XULF
                    (Context => "purge",
                     Event   => "incomplete",
                     Reason  => "purge-row",
                     File    => "src/activitypub/dasyure_queue.adb",
                     Line    => 1,
                     Extra   =>
                       Dasyure_Log.Field ("target", To_String (Item.Name))
                       & Dasyure_Log.Field
                           ("instance", Boolean'Image (Item.Instance))
                       & Dasyure_Log.Field
                           ("incomplete-runs",
                            Dasyure_Purge_Backoff.Failures
                              (Backoff, Key (Item)))
                       & Dasyure_Log.Field ("retry-in-seconds", Wait)
                       & Dasyure_Log.Field ("retry", "true"),
                     Required_Fields =>
                       "target,instance,incomplete-runs,retry-in-seconds,retry");
               end if;
            end if;
         end;
      end loop;
   exception
      when others =>
         Dasyure_Log.Error_XULF
           (Context => "purge",
            Event   => "failed",
            Reason  => "exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 1,
            Extra   => Dasyure_Log.Field ("retry", "next-run"),
            Required_Fields => "retry");
   end Run_Purges;


   procedure RSS_Poll_Hashtags
     (Config : Dasyure_Server_Config.Server_Config)
   is
   begin
      --  Feeds are accounts now (doc/feed-actors.md): each reads its own
      --  feed and posts as itself.
      Dasyure_Feeds.Poll_All (Config);
   end RSS_Poll_Hashtags;

   procedure Process_Queue_Item
     (Config   : Dasyure_Server_Config.Server_Config;
      Item     : in out Dasyure_JSON.Value;
      Has_User : Boolean;
      User     : Dasyure_Storage.User;
      Principal_UID : String;
      Verified_Key_ID : String;
      Envelope_Source :
        Dasyure_Spool_Envelope_Helpers.Envelope_Source;
      Parent_Job_ID : String;
      Parent_Order_Key : String;
      Count    : in out Natural;
      Outcome  : out Dasyure_Spool_Helpers.Job_Result)
   is separate;

   --  How the one thread that writes the timelines keeps up, an hour at
   --  a time: whether a pool of them, one per timeline, is worth having.
   --  The federated timeline is kept apart from the users' ones, since a
   --  pool would not split it.  The hour is written by the first job
   --  after it ends; an hour without jobs writes nothing.
   type Local_Timing_Kind is (Federated_Timing, User_Timing);

   type Local_Timing_Counts is record
      Jobs        : Natural := 0;
      Wait_Max_S  : Natural := 0;
      Run_Total_Ms : Natural := 0;
      Run_Max_Ms  : Natural := 0;
   end record;

   type Local_Timing_Hour is array (Local_Timing_Kind) of Local_Timing_Counts;

   package Partition_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (Element_Type        => String,
      Hash                => Ada.Strings.Hash,
      Equivalent_Elements => "=");

   protected Local_Timing is
      procedure Note
        (Kind      : Local_Timing_Kind;
         Partition : String;
         Wait_S    : Natural;
         Run_Ms    : Natural;
         Ended     : out Boolean;
         Hour      : out Local_Timing_Hour;
         User_Partitions : out Natural);
   private
      Started    : Ada.Calendar.Time := Ada.Calendar.Clock;
      Counts     : Local_Timing_Hour;
      Partitions : Partition_Sets.Set;
   end Local_Timing;

   protected body Local_Timing is
      procedure Note
        (Kind      : Local_Timing_Kind;
         Partition : String;
         Wait_S    : Natural;
         Run_Ms    : Natural;
         Ended     : out Boolean;
         Hour      : out Local_Timing_Hour;
         User_Partitions : out Natural)
      is
         Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      begin
         Ended := Now - Started >= 3_600.0;
         Hour := Counts;
         User_Partitions := Natural (Partitions.Length);
         if Ended then
            Started := Now;
            Counts := [others => <>];
            Partitions.Clear;
         end if;
         declare
            C : Local_Timing_Counts renames Counts (Kind);
         begin
            C.Jobs := C.Jobs + 1;
            C.Wait_Max_S := Natural'Max (C.Wait_Max_S, Wait_S);
            C.Run_Total_Ms :=
              (if C.Run_Total_Ms > Natural'Last - Run_Ms then Natural'Last
               else C.Run_Total_Ms + Run_Ms);
            C.Run_Max_Ms := Natural'Max (C.Run_Max_Ms, Run_Ms);
         end;
         if Kind = User_Timing then
            Partitions.Include (Partition);
         end if;
      end Note;
   end Local_Timing;

   procedure Note_Local_Timing
     (Kind      : Local_Timing_Kind;
      Partition : String;
      Queue_ID  : String;
      Run       : Duration)
   is
      Arrival : constant Dasyure_Spool_Helpers.V2_Queue_ID_Metadata :=
        Dasyure_Spool_Helpers.Parse_V2_Queue_ID (Queue_ID);
      Now_Us : constant Long_Long_Integer :=
        Long_Long_Integer
          (Dasyure_Durable_Spool.V2.Current_Unix_Microseconds);
      Wait_S : constant Natural :=
        (if not Arrival.Valid or else Arrival.Timestamp_Us >= Now_Us then 0
         else Natural (Long_Long_Integer'Min
                         ((Now_Us - Arrival.Timestamp_Us) / 1_000_000,
                          Long_Long_Integer (Natural'Last))));
      Run_Ms : constant Natural :=
        Natural (Duration'Min (Duration'Max (Run, 0.0), 86_400.0) * 1_000);
      Ended : Boolean;
      Hour : Local_Timing_Hour;
      User_Partitions : Natural;

      function Fields (Prefix : String; C : Local_Timing_Counts) return String
      is (Dasyure_Log.Field (Prefix & "-jobs", C.Jobs)
          & Dasyure_Log.Field (Prefix & "-wait-max-s", C.Wait_Max_S)
          & Dasyure_Log.Field (Prefix & "-run-total-ms", C.Run_Total_Ms)
          & Dasyure_Log.Field (Prefix & "-run-max-ms", C.Run_Max_Ms));
   begin
      Local_Timing.Note
        (Kind, Partition, Wait_S, Run_Ms, Ended, Hour, User_Partitions);
      if Ended then
         Dasyure_Log.Info_XULF
           (Context => "spool.local",
            Event   => "hour",
            Reason  => "timing",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 1,
            Site    => "xulf-5a2e8c17-93d4-4b6f-a0e1-7c4d29b86f35",
            Extra   =>
              Fields ("federated", Hour (Federated_Timing))
              & Fields ("user", Hour (User_Timing))
              & Dasyure_Log.Field ("user-timelines", User_Partitions)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "federated-jobs,federated-wait-max-s,federated-run-total-ms,"
              & "federated-run-max-ms,user-jobs,user-wait-max-s,"
              & "user-run-total-ms,user-run-max-ms,user-timelines,retry");
      end if;
   end Note_Local_Timing;

   function Process_Durable_Partition
     (Config   : Dasyure_Server_Config.Server_Config;
      Scope    : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
      UID      : String;
      Has_User : Boolean;
      User     : Dasyure_Storage.User;
      Folder   : Dasyure_Spool_Helpers.V2_Worker_Folder;
      Is_Local : Boolean := False;
      Timeline : Dasyure_Spool_Helpers.V2_Local_Timeline :=
        Dasyure_Spool_Helpers.V2_Local_Federated;
      --  A job already taken from a memory state's queue: worked alone,
      --  on its queue handle, and never left held.
      Is_Taken    : Boolean := False;
      Given_Queue : Dasyure_Durable_Spool.V2.Queue_Handle :=
        Dasyure_Durable_Spool.V2.No_Queue;
      Given_Job   : Dasyure_Durable_Spool.V2.Claimed_Job :=
        Dasyure_Durable_Spool.V2.No_Job)
      return Natural
   is
      Job : Dasyure_Durable_Spool.V2.Claimed_Job;
      Taken_Used : Boolean := False;
      use type Dasyure_Durable_Spool.V2.Business_Claim_Status;
      use type Dasyure_Durable_Spool.V2.Completion_Status;
      use type Dasyure_Spool_Helpers.Completion_Disposition;
      Queue : Dasyure_Durable_Spool.V2.Queue_Handle;
      Count : Natural := 0;
      Partition_Turn : constant := 16;
      Taken : Natural := 0;
      Started : Ada.Calendar.Time;
      Retry_Max : constant Natural :=
        Dasyure_Queue_Worker_Helpers.Effective_Output_Retry_Max
          (Config.Queue_Retry_Max);
      --  How long work waiting on an unreachable remote sleeps in
      --  deferred between two attempts.
      Remote_Retry_Interval_Us : constant
        Dasyure_Spool_Helpers.V2_Timestamp := 4 * 3_600 * 1_000_000;

      --  An audience copy that has waited three days, of any kind: the
      --  bound that makes every copy leave its door (doc/audience.md).
      function Audience_Stale
        (Envelope : Dasyure_Spool_Envelope.V2.Decoded_Envelope)
         return Boolean
      is
         use type Dasyure_Spool_Helpers.V2_Timestamp;
         Limit_Us : constant Dasyure_Spool_Helpers.V2_Timestamp :=
           3 * 24 * 3_600 * 1_000_000;
         Now : constant Dasyure_Spool_Helpers.V2_Timestamp :=
           Dasyure_Durable_Spool.V2.Current_Unix_Microseconds;
         Created : constant Dasyure_Spool_Helpers.V2_Timestamp :=
           Dasyure_Spool_Envelope.V2.Created_Us (Envelope);
      begin
         return Now > Created and then Now - Created > Limit_Us;
      end Audience_Stale;

      --  A step that failed leaves its control where it is, and the
      --  folder's next pass reads it from there.  Nothing is held in
      --  memory to forget.
      procedure Invalidate_Current (Reason : String) is
      begin
         Dasyure_Log.Error_XULF
           (Context => "queue.worker", Event => "step-failed",
            Reason => Reason,
            File => "src/activitypub/dasyure_queue.adb", Line => 1,
            Site => "xulf-0f7c2a91-5b3e-4d86-9a14-c27e8b5d3f60",
            Extra => Dasyure_Log.Field ("uid", (if UID = "" then "n/a" else UID))
              & Dasyure_Log.Field
                ("folder", Dasyure_Spool_Helpers.V2_State_Directory_Name (Folder))
              & Dasyure_Log.Field ("retry", "next-pass"),
            Required_Fields => "uid,folder,retry");
      end Invalidate_Current;
   begin
      --  A timeline still moving from the earlier store takes no job: they
      --  wait here, in their order, until its Maildir is ready.
      if Is_Local
        and then Folder in Dasyure_Spool_Helpers.V2_Local
      then
         declare
            use Dasyure_Spool_Helpers;
            Target : constant Dasyure_Local_Delivery.Delivery_Target :=
              (case Timeline is
                  when V2_Local_Federated =>
                    Dasyure_Local_Delivery.Federated_Target (Config),
                  when V2_Local_Home =>
                    Dasyure_Local_Delivery.User_Target
                      (User, Dasyure_Local_Delivery.Home_Timeline),
                  when V2_Local_Notifications =>
                    Dasyure_Local_Delivery.User_Target
                      (User, Dasyure_Local_Delivery.Notifications_Timeline),
                  when V2_Local_Groups =>
                    Dasyure_Local_Delivery.User_Target
                      (User, Dasyure_Local_Delivery.Groups_Timeline),
                  when V2_Local_Authored =>
                    Dasyure_Local_Delivery.User_Target
                      (User, Dasyure_Local_Delivery.Authored_Timeline));
         begin
            if not Dasyure_Local_Delivery.Ready (Target) then
               if Is_Taken then
                  --  Not ready yet: it waits in stalled a minute, its
                  --  attempts not counted, rather than go round its queue.
                  declare
                     Held_Queue : Dasyure_Durable_Spool.V2.Queue_Handle :=
                       Given_Queue;
                     Held_Job : Dasyure_Durable_Spool.V2.Claimed_Job :=
                       Given_Job;
                     Held : Dasyure_Durable_Spool.V2.Completion_Status;
                     use type Dasyure_Durable_Spool.V2.Completion_Status;
                  begin
                     Dasyure_Durable_Spool.V2.Hold_Local
                       (Held_Queue, Held_Job,
                        Dasyure_Durable_Spool.V2.Current_Unix_Microseconds
                        + 60_000_000,
                        Held);
                     if Held /= Dasyure_Durable_Spool.V2.Completion_Succeeded
                     then
                        Dasyure_Durable_Spool.V2.Abandon
                          (Held_Queue, Held_Job);
                        Invalidate_Current ("hold-local-failed");
                     end if;
                  end;
                  return 1;
               end if;
               return 0;
            end if;
         end;
      end if;
      --  The queue is opened from the disk on every pass; nothing of it
      --  is kept between passes.
      declare
         Opened : Dasyure_Durable_Spool.V2.Open_Status;
         use type Dasyure_Durable_Spool.V2.Open_Status;
      begin
         if Is_Taken then
            Queue := Given_Queue;
            Opened := Dasyure_Durable_Spool.V2.Queue_Ready;
         elsif Is_Local then
            Dasyure_Durable_Spool.V2.Open_Local_Queue
              (Base       => To_String (Config.Basedir),
               UID        => UID,
               Timeline   => Timeline,
               Generation => Dasyure_Spool_V2_Runtime.Generation,
               Now_Us     => Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
               Queue      => Queue,
               Status     => Opened);
         else
            Dasyure_Durable_Spool.V2.Open_Queue
              (Base       => To_String (Config.Basedir),
               Scope      => Scope,
               UID        => UID,
               Generation => Dasyure_Spool_V2_Runtime.Generation,
               Now_Us     => Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
               Queue      => Queue,
               Status     => Opened);
         end if;
         if Opened /= Dasyure_Durable_Spool.V2.Queue_Ready then
            return 0;
         end if;
      end;

      --  One folder, one worker.  This call reads the folder it was
      --  given and no other; the three that used to be run in turn
      --  here are three threads now.
      Stages :
      for Stage in Folder .. Folder loop
         loop
            --  One worker walks every partition of its folder: a turn
            --  takes a few jobs from each, not all of one.  Draining one
            --  first, four thousand purge deletes in one Home held every
            --  other timeline of the instance for hours.  What is left
            --  waits for the next pass, in its order, and the worker does
            --  not sleep on it: a turn of dispatches alone counts none.
            if Taken = Partition_Turn then
               Count := Count + 1;
               exit Stages;
            end if;
            Taken := Taken + 1;
            --  An audience door sends on the network inside its turn: it
            --  says it moves at each copy, not once a turn, or a turn of
            --  slow servers looks to the watchdog like a stuck thread.
            if Taken > 1 and then Folder in Dasyure_Spool_Helpers.V2_Audience_State
            then
               Dasyure_Spool_Gauges.Advance
                 (Dasyure_Spool_Gauges.Of_State (Folder));
            end if;
            declare
               Claim_Status : Dasyure_Durable_Spool.V2.Business_Claim_Status;
            begin
               if Is_Taken then
                  exit Stages when Taken_Used;
                  Taken_Used := True;
                  Job := Given_Job;
                  Claim_Status := Dasyure_Durable_Spool.V2.Job_Ready;
               else
                  Dasyure_Durable_Spool.V2.Claim_Next
                    (Queue,
                     Stage,
                     Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
                     Claim_Status,
                     Job);
               end if;
               exit when Claim_Status =
                 Dasyure_Durable_Spool.V2.No_Eligible_Job;

               if Claim_Status =
                 Dasyure_Durable_Spool.V2.Spool_IO_Failure
               then
                  Invalidate_Current ("claim-io-failure");
                  exit Stages;
               end if;

               if Claim_Status =
                 Dasyure_Durable_Spool.V2.Invalid_Job_Quarantined
               then
                  Count := Count + 1;
               elsif Claim_Status = Dasyure_Durable_Spool.V2.Job_Ready then
                  --  An audience door ends every copy in a final state,
                  --  whatever is raised while it is worked: one left in
                  --  place would be taken first on every pass and block
                  --  its door (doc/audience.md).
                  begin
                     declare
                        Envelope : constant
                          Dasyure_Spool_Envelope.V2.Decoded_Envelope :=
                            Dasyure_Durable_Spool.V2.Envelope (Job);
                        Item : Dasyure_JSON.Value :=
                          Dasyure_Spool_Envelope.V2.Data (Envelope);
                        Outcome : Dasyure_Spool_Helpers.Job_Result;
                        Retry : constant Natural :=
                          Dasyure_Spool_Envelope.V2.Retry_Count (Envelope);
                        Decision : Dasyure_Spool_Helpers.Completion_Decision;
                        Completion : Dasyure_Durable_Spool.V2.Completion_Status :=
                          Dasyure_Durable_Spool.V2.Completion_Invalid;
                     begin
                        --  A delivery that has not reached its door
                        --  yet -- scheduled for later and now due, or
                        --  left in ready by an older version -- moves
                        --  there and is taken by the stage that reads
                        --  that door, on this same pass.
                        if Dasyure_Durable_Spool.V2.Needs_Dispatch (Job)
                        then
                           Dasyure_Durable_Spool.V2.Dispatch
                             (Queue, Job, Completion);
                           if Completion /=
                             Dasyure_Durable_Spool.V2.Completion_Succeeded
                           then
                              Invalidate_Current ("dispatch-failed");
                              exit Stages;
                           end if;
                        elsif Folder in Dasyure_Spool_Helpers.V2_Audience_State
                          and then Audience_Stale (Envelope)
                        then
                           --  Best effort has an end: three days, whatever
                           --  the copy carries (doc/audience.md).
                           declare
                              Expired_ID : constant String :=
                                Dasyure_Durable_Spool.V2.Queue_ID (Job);
                           begin
                              Dasyure_Durable_Spool.V2.Expire
                                (Queue, Job,
                                 Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
                                 Completion);
                              if Completion /=
                                Dasyure_Durable_Spool.V2.Completion_Succeeded
                              then
                                 Invalidate_Current ("audience-expire-failed");
                                 exit Stages;
                              end if;
                              Dasyure_Log.Info_XULF
                                (Context => "queue.audience",
                                 Event   => "expired",
                                 Reason  => "waited-three-days",
                                 File    => "src/activitypub/dasyure_queue.adb",
                                 Line    => 1,
                                 Site    => "xulf-6e1a8f35-c27b-4d90-a3e4-0b75d29f8c16",
                                 Extra   =>
                                   Dasyure_Log.Field
                                     ("folder",
                                      Dasyure_Spool_Helpers.V2_State_Directory_Name
                                        (Folder))
                                   & Dasyure_Log.Field ("queue-id", Expired_ID)
                                   & Dasyure_Log.Field ("retry", "false"),
                                 Required_Fields => "folder,queue-id,retry");
                           end;
                        else
                           Dasyure_JSON.Set_Field (Item, "type",
                              Dasyure_Spool_Envelope_Helpers.Kind_Name
                                (Dasyure_Spool_Envelope.V2.Kind (Envelope)));
                           Dasyure_JSON.Set_Field (Item, "retries", Integer (Retry));
                           --  What this job learns about unreachable remotes
                           --  is its own, not the previous job's.
                           Dasyure_Remote_Failure.Clear;
                           Started := Ada.Calendar.Clock;
                           Process_Queue_Item
                             (Config,
                              Item,
                              Has_User,
                              User,
                              Dasyure_Spool_Envelope.V2.UID (Envelope),
                              Dasyure_Spool_Envelope.V2.Verified_Key_ID (Envelope),
                              Dasyure_Spool_Envelope.V2.Source (Envelope),
                              Dasyure_Queue_Worker_Helpers.Parent_Identity
                                (Dasyure_Spool_Envelope.V2.Logical_ID (Envelope),
                                 "spool-v2:"
                                 & (if Has_User then "user:" & UID else "global")
                                 & ":" & Dasyure_Durable_Spool.V2.Queue_ID (Job)),
                              Dasyure_Durable_Spool.V2.Queue_ID (Job),
                              Count,
                              Outcome);
                           if Is_Local
                             and then Folder in Dasyure_Spool_Helpers.V2_Local
                           then
                              Note_Local_Timing
                                ((if Has_User then User_Timing else Federated_Timing),
                                 UID & "/"
                                 & Dasyure_Spool_Helpers.V2_Local_Timeline'Image
                                     (Timeline),
                                 Dasyure_Durable_Spool.V2.Queue_ID (Job),
                                 Ada.Calendar.Clock - Started);
                           end if;
                           --  Audience has one try: whatever went wrong, even
                           --  an exception, ends in terminal, never a deferral
                           --  the table refuses (doc/audience.md).
                           Decision := Dasyure_Spool_Helpers.Decide_Completion
                             (Outcome, Retry,
                              (if Folder in Dasyure_Spool_Helpers.V2_Audience_State
                               then 0 else Retry_Max),
                              Remote => Folder not in Dasyure_Spool_Helpers.V2_Audience_State
                                and then Dasyure_Remote_Failure.Noted);

                           if Decision.Disposition =
                             Dasyure_Spool_Helpers.Acknowledge
                           then
                              Dasyure_Durable_Spool.V2.Finish
                                (Queue, Job, Completion);
                           elsif Decision.Disposition =
                             Dasyure_Spool_Helpers.Defer_For_Retry
                           then
                              declare
                                 Retry_Delay : constant Natural :=
                                   Dasyure_Queue_Worker_Helpers.Retry_Delay_Seconds
                                     (Decision.Retry_Count,
                                      Config.Queue_Retry_Minutes);
                                 Now : constant
                                   Dasyure_Spool_Helpers.V2_Timestamp :=
                                     Dasyure_Durable_Spool.V2
                                       .Current_Unix_Microseconds;
                                 Delay_Us : constant
                                   Dasyure_Spool_Helpers.V2_Timestamp :=
                                     Dasyure_Spool_Helpers.V2_Timestamp
                                       (Retry_Delay) * 1_000_000;
                                 Due : constant
                                   Dasyure_Spool_Helpers.V2_Timestamp :=
                                     (if Delay_Us >
                                           Dasyure_Spool_Helpers.V2_Timestamp'Last
                                             - Now
                                      then Dasyure_Spool_Helpers.V2_Timestamp'Last
                                      else Now + Delay_Us);
                              begin
                                 --  A delivery says itself why it failed; any
                                 --  other job would be retried in silence until
                                 --  it was given up.
                                 if String_Field (Item, "type") /= "output" then
                                    Dasyure_Log.Warn_XULF
                                      (Context => "queue.worker",
                                       Event   => "deferred",
                                       Reason  => "transient-error",
                                       File    => "src/activitypub/dasyure_queue.adb",
                                       Line    => 1,
                                       Site    => "xulf-dc7ba6e8-0dd9-497e-ad16-150b84ee02dc",
                                       Extra   =>
                                         Dasyure_Log.Field
                                           ("queue-id",
                                            Dasyure_Durable_Spool.V2.Queue_ID (Job))
                                         & Dasyure_Log.Field
                                           ("type", String_Field (Item, "type"))
                                         & Dasyure_Log.Field
                                           ("uid", (if Has_User then UID else "n/a"))
                                         --  Which object or activity: the
                                         --  queue id alone names neither.
                                         & Dasyure_Log.Field
                                           ("target",
                                            (if String_Field (Item, "message") /= ""
                                             then String_Field (Item, "message")
                                             elsif String_Field (Item, "object") /= ""
                                             then String_Field (Item, "object")
                                             else String_Field
                                               (Object_Field (Item, "message"), "id",
                                                "n/a")))
                                         & Dasyure_Log.Field
                                           ("retry-count", Integer (Decision.Retry_Count))
                                         & Dasyure_Log.Field
                                           ("delay-seconds", Retry_Delay)
                                         & Dasyure_Log.Field ("retry", "true"),
                                       Required_Fields =>
                                         "queue-id,type,uid,target,retry-count,"
                                         & "delay-seconds,retry");
                                 end if;
                                 Dasyure_Durable_Spool.V2.Defer
                                   (Queue, Job, Due, Decision.Retry_Count, Completion,
                                    Output_Status =>
                                      (Known => String_Field (Item, "type") = "output",
                                       Code => Natural_Field (Item, "p_status")));
                              end;
                           elsif Decision.Disposition =
                             Dasyure_Spool_Helpers.Defer_For_Remote
                           then
                              --  The quick retries are spent and the remote
                              --  is still not answering: wait with the
                              --  unreachable peers and look again in four
                              --  hours, for as long as the decision allows.
                              declare
                                 Now : constant
                                   Dasyure_Spool_Helpers.V2_Timestamp :=
                                     Dasyure_Durable_Spool.V2
                                       .Current_Unix_Microseconds;
                                 Delay_Us : constant
                                   Dasyure_Spool_Helpers.V2_Timestamp :=
                                     Remote_Retry_Interval_Us;
                                 Due : constant
                                   Dasyure_Spool_Helpers.V2_Timestamp :=
                                     (if Delay_Us >
                                           Dasyure_Spool_Helpers.V2_Timestamp'Last
                                             - Now
                                      then Dasyure_Spool_Helpers.V2_Timestamp'Last
                                      else Now + Delay_Us);
                              begin
                                 Dasyure_Log.Warn_XULF
                                   (Context => "queue.worker",
                                    Event   => "deferred",
                                    Reason  => "remote-unreachable",
                                    File    => "src/activitypub/dasyure_queue.adb",
                                    Line    => 1,
                                    Extra   =>
                                      Dasyure_Log.Field
                                        ("queue-id",
                                         Dasyure_Durable_Spool.V2.Queue_ID (Job))
                                      & Dasyure_Log.Field
                                        ("type", String_Field (Item, "type"))
                                      & Dasyure_Log.Field
                                        ("remote", Dasyure_Remote_Failure.Reason)
                                      & Dasyure_Log.Field
                                        ("retry-count", Decision.Retry_Count)
                                      & Dasyure_Log.Field ("retry", "true"),
                                    Required_Fields =>
                                      "queue-id,type,remote,retry-count,retry");
                                 Dasyure_Durable_Spool.V2.Defer
                                   (Queue, Job, Due, Decision.Retry_Count, Completion,
                                    Remote     => True,
                                    Last_Error => Dasyure_Remote_Failure.Reason);
                              end;
                           else
                              if Decision.Disposition =
                                Dasyure_Spool_Helpers.Quarantine_Exhausted
                                and then Dasyure_Remote_Failure.Noted
                                and then Folder not in
                                  Dasyure_Spool_Helpers.V2_Audience_State
                              then
                                 --  Three days of a remote that never
                                 --  answered: given up, and said so.  The
                                 --  remote failed, not Dasyure: a warning.
                                 Dasyure_Log.Warn_XULF
                                   (Context => "queue.worker",
                                    Event   => "exhausted",
                                    Reason  => "remote-unreachable",
                                    File    => "src/activitypub/dasyure_queue.adb",
                                    Line    => 1,
                                    Extra   =>
                                      Dasyure_Log.Field
                                        ("queue-id",
                                         Dasyure_Durable_Spool.V2.Queue_ID (Job))
                                      & Dasyure_Log.Field
                                        ("type", String_Field (Item, "type"))
                                      & Dasyure_Log.Field
                                        ("remote", Dasyure_Remote_Failure.Reason)
                                      & Dasyure_Log.Field ("retry", "false"),
                                    Required_Fields =>
                                      "queue-id,type,remote,retry");
                              end if;
                              --  Every job that stops in terminal says so once,
                              --  with why: the move alone left no trace.  A
                              --  permanent result is a decision -- a blocked
                              --  actor, a Reject of nothing -- so a warning,
                              --  and so is a remote that never answered;
                              --  an invalid or exhausted one is a failure.
                              declare
                                 Extra : constant String :=
                                   Dasyure_Log.Field
                                     ("queue-id", Dasyure_Durable_Spool.V2.Queue_ID (Job))
                                   & Dasyure_Log.Field
                                     ("type",
                                      Dasyure_Spool_Envelope_Helpers.Kind_Name
                                        (Dasyure_Spool_Envelope.V2.Kind (Envelope)))
                                   & Dasyure_Log.Field ("uid", (if UID = "" then "n/a" else UID))
                                   & Dasyure_Log.Field ("retry", "false");
                                 Why : constant String :=
                                   Dasyure_Spool_Helpers.Completion_Disposition'Image
                                     (Decision.Disposition);
                              begin
                                 if Folder in Dasyure_Spool_Helpers.V2_Audience_State
                                   and then Decision.Disposition =
                                     Dasyure_Spool_Helpers.Quarantine_Invalid
                                 then
                                    --  An audience control we wrote and
                                    --  cannot read: ours to fix.
                                    Dasyure_Log.Error_XULF
                                      (Context => "queue.audience", Event => "invalid",
                                       Reason => Why,
                                       File => "src/activitypub/dasyure_queue.adb", Line => 1,
                                       Site => "xulf-9f4b2d60-18ce-4a7e-b3d5-7c0e61a2f948",
                                       Extra => Extra,
                                       Required_Fields => "queue-id,type,uid,retry");
                                 elsif Folder in Dasyure_Spool_Helpers.V2_Audience_State
                                 then
                                    --  Withdrawn (said by the worker) or
                                    --  an exception (said at ERR by the
                                    --  worker): once more at debug.
                                    Dasyure_Log.Debug_XULF
                                      (Context => "queue.worker", Event => "audience-stopped",
                                       Reason => Why,
                                       File => "src/activitypub/dasyure_queue.adb", Line => 1,
                                       Site => "xulf-5a0c7e19-3b64-4d2f-8e91-c6d2a74b0f35",
                                       Extra => Extra,
                                       Required_Fields => "queue-id,type,uid,retry");
                                 elsif Decision.Disposition =
                                   Dasyure_Spool_Helpers.Quarantine_Permanent
                                   or else
                                     (Decision.Disposition =
                                        Dasyure_Spool_Helpers.Quarantine_Exhausted
                                      and then
                                        (Dasyure_Remote_Failure.Noted
                                         or else Dasyure_Remote_Failure
                                                   .Not_Contacted))
                                 then
                                    Dasyure_Log.Warn_XULF
                                      (Context => "queue.worker", Event => "job-stopped",
                                       Reason => Why,
                                       File => "src/activitypub/dasyure_queue.adb", Line => 1,
                                       Site => "xulf-1e6a9c3d-48b2-4f7e-9d05-a3c7e2b6f418",
                                       Extra => Extra,
                                       Required_Fields => "queue-id,type,uid,retry");
                                 else
                                    Dasyure_Log.Error_XULF
                                      (Context => "queue.worker", Event => "job-stopped",
                                       Reason => Why,
                                       File => "src/activitypub/dasyure_queue.adb", Line => 1,
                                       Site => "xulf-b4c81e2a-9d57-4f03-a6e2-5f19c8d0b734",
                                       Extra => Extra,
                                       Required_Fields => "queue-id,type,uid,retry");
                                 end if;
                              end;
                              case Decision.Disposition is
                                 when Dasyure_Spool_Helpers.Quarantine_Permanent =>
                                    Dasyure_Durable_Spool.V2.Fail
                                      (Queue, Job,
                                       Dasyure_Durable_Spool.V2
                                         .Current_Unix_Microseconds,
                                       Completion);
                                 when Dasyure_Spool_Helpers.Quarantine_Exhausted =>
                                    Dasyure_Durable_Spool.V2.Exhaust
                                      (Queue, Job,
                                       Dasyure_Durable_Spool.V2
                                         .Current_Unix_Microseconds,
                                       Completion,
                                       Last_Error =>
                                         Dasyure_Remote_Failure.Reason);
                                 when Dasyure_Spool_Helpers.Quarantine_Invalid =>
                                    Dasyure_Durable_Spool.V2.Quarantine
                                      (Queue, Job,
                                       Dasyure_Durable_Spool.V2
                                         .Current_Unix_Microseconds,
                                       Completion);
                                 when others =>
                                    Completion :=
                                      Dasyure_Durable_Spool.V2.Completion_Invalid;
                              end case;
                           end if;

                           if Completion /=
                             Dasyure_Durable_Spool.V2.Completion_Succeeded
                           then
                              Invalidate_Current ("completion-transition-failed");
                              exit Stages;
                           end if;
                        end if;
                     end;
                  exception
                     when Error : others =>
                        if Folder not in Dasyure_Spool_Helpers.V2_Audience_State
                          or else not Dasyure_Durable_Spool.V2.Is_Claimed (Job)
                        then
                           raise;
                        end if;
                        declare
                           Completion : Dasyure_Durable_Spool.V2.Completion_Status;
                        begin
                           Dasyure_Durable_Spool.V2.Exhaust
                             (Queue, Job,
                              Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
                              Completion,
                              Ada.Exceptions.Exception_Name (Error));
                           Dasyure_Log.Error_XULF
                             (Context => "queue.audience",
                              Event   => "job-failed",
                              Reason  => "exception",
                              File    => "src/activitypub/dasyure_queue.adb",
                              Line    => 1,
                              Site    => "xulf-2b7c4e91-d06a-4f38-8e25-61a9f3c07db4",
                              Extra   =>
                                Dasyure_Log.Field
                                  ("folder",
                                   Dasyure_Spool_Helpers.V2_State_Directory_Name
                                     (Folder))
                                & Dasyure_Log.Field
                                  ("exception", Ada.Exceptions.Exception_Name (Error))
                                & Dasyure_Log.Field
                                  ("terminal",
                                   (if Dasyure_Durable_Spool.V2."="
                                         (Completion,
                                          Dasyure_Durable_Spool.V2.Completion_Succeeded)
                                    then "true" else "false"))
                                & Dasyure_Log.Field ("retry", "false"),
                              Required_Fields => "folder,exception,terminal,retry");
                           if Dasyure_Durable_Spool.V2."/="
                               (Completion,
                                Dasyure_Durable_Spool.V2.Completion_Succeeded)
                           then
                              Invalidate_Current ("audience-terminal-failed");
                              exit Stages;
                           end if;
                        end;
                  end;
               end if;
            end;
         end loop;
      end loop Stages;
      --  A job taken from memory and neither finished nor moved goes back
      --  into its queue: a held message is never let go.
      if Is_Taken and then Dasyure_Durable_Spool.V2.Is_Claimed (Job) then
         Dasyure_Durable_Spool.V2.Abandon (Queue, Job);
         Invalidate_Current ("taken-job-returned");
      end if;
      return Count;
   exception
      when Error : others =>
         if Is_Taken and then Dasyure_Durable_Spool.V2.Is_Claimed (Job) then
            Dasyure_Durable_Spool.V2.Abandon (Queue, Job);
         end if;
         Invalidate_Current ("partition-exception");
         Dasyure_Log.Error_XULF
           (Context => "queue.worker",
            Event   => "partition-failed",
            Reason  => "durable-partition-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 9625,
            Extra   =>
              Dasyure_Log.Field ("action", "process-partition")
              & Dasyure_Log.Field ("uid", (if UID = "" then "n/a" else UID))
              & Dasyure_Log.Field ("processed-count", Integer (Count))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "true"));
         return Count;
   end Process_Durable_Partition;

   function Process_Global
     (Config  : Dasyure_Server_Config.Server_Config;
      Folder  : Dasyure_Spool_Helpers.V2_Worker_Folder)
      return Natural
   is
      Empty_User : Dasyure_Storage.User;
      Work_Count : constant Natural :=
        Process_Durable_Partition
          (Config,
           Dasyure_Spool_Envelope_Helpers.Global_Scope,
           "",
           False,
           Empty_User,
           Folder);
      --  Audience's doors hold global controls only (doc/audience.md).
      Local_Count : constant Natural :=
        (if Folder in Dasyure_Spool_Helpers.V2_Audience_State then 0
         else Process_Durable_Partition
          (Config,
           Dasyure_Spool_Envelope_Helpers.Global_Scope,
           "",
           False,
           Empty_User,
           Folder,
           Is_Local => True,
           Timeline => Dasyure_Spool_Helpers.V2_Local_Federated));
   begin
      return Work_Count + Local_Count;
   end Process_Global;

   function Process_Memory
     (Config : Dasyure_Server_Config.Server_Config;
      Folder : Dasyure_Spool_Helpers.V2_Worker_Folder;
      Wait   : Duration) return Natural
   is
      use type Dasyure_Durable_Spool.V2.Business_Claim_Status;
      use type Dasyure_Spool_Helpers.V2_Partition_Kind;
      package H renames Dasyure_Spool_Helpers;
      Queue : Dasyure_Durable_Spool.V2.Queue_Handle;
      Job : Dasyure_Durable_Spool.V2.Claimed_Job;
      Status : Dasyure_Durable_Spool.V2.Business_Claim_Status;
   begin
      Dasyure_Durable_Spool.V2.Take_Next (Folder, Wait, Queue, Job, Status);
      if Status = Dasyure_Durable_Spool.V2.Invalid_Job_Quarantined then
         return 1;
      elsif Status = Dasyure_Durable_Spool.V2.Spool_IO_Failure then
         --  Taken and given back, unworkable now (said where it failed):
         --  a pause, so the worker does not turn on it.
         delay 1.0;
         return 0;
      elsif Status /= Dasyure_Durable_Spool.V2.Job_Ready then
         return 0;
      end if;
      declare
         Name : constant String :=
           Dasyure_Durable_Spool.V2.Partition_Name (Queue);
         Kind : constant H.V2_Partition_Kind := H.Parse_V2_Partition (Name);
         UID : constant String :=
           (if Kind = H.V2_Invalid_Partition then ""
            else H.V2_Partition_UID (Name));
         User : Dasyure_Storage.User;
         Has_User : Boolean := False;
         Is_Local : constant Boolean :=
           Kind in H.V2_Local_Federated_Partition | H.V2_Local_Home_Partition
                 | H.V2_Local_Notifications_Partition
                 | H.V2_Local_Groups_Partition | H.V2_Local_Authored_Partition;
         Timeline : constant H.V2_Local_Timeline :=
           (case Kind is
              when H.V2_Local_Home_Partition => H.V2_Local_Home,
              when H.V2_Local_Notifications_Partition =>
                H.V2_Local_Notifications,
              when H.V2_Local_Groups_Partition => H.V2_Local_Groups,
              when H.V2_Local_Authored_Partition => H.V2_Local_Authored,
              when others => H.V2_Local_Federated);
      begin
         --  The system user federated is no account: its jobs run with no
         --  user, and Process_Queue_Item knows them by the UID.
         if UID /= "" and then UID /= Dasyure_Storage.Federated_UID then
            Has_User := Dasyure_Storage.Open_User (Config, UID, User);
            if not Has_User then
               --  The account is gone: nothing can be done for it, and it
               --  stops in terminal like any job that cannot run.
               declare
                  Stopped : Dasyure_Durable_Spool.V2.Completion_Status;
                  use type Dasyure_Durable_Spool.V2.Completion_Status;
               begin
                  Dasyure_Durable_Spool.V2.Fail
                    (Queue, Job,
                     Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
                     Stopped);
                  if Stopped /= Dasyure_Durable_Spool.V2.Completion_Succeeded
                  then
                     Dasyure_Durable_Spool.V2.Abandon (Queue, Job);
                  end if;
               end;
               return 1;
            end if;
         end if;
         return Count : constant Natural := Process_Durable_Partition
           (Config,
            (if UID = "" then Dasyure_Spool_Envelope_Helpers.Global_Scope
             else Dasyure_Spool_Envelope_Helpers.User_Scope),
            UID, Has_User, User, Folder,
            Is_Local    => Is_Local,
            Timeline    => Timeline,
            Is_Taken    => True,
            Given_Queue => Queue,
            Given_Job   => Job)
         do
            Dasyure_Durable_Spool.V2.Clear_Current_Job;
         end return;
      end;
   exception
      when others =>
         if Dasyure_Durable_Spool.V2.Is_Claimed (Job) then
            Dasyure_Durable_Spool.V2.Abandon (Queue, Job);
         end if;
         Dasyure_Durable_Spool.V2.Clear_Current_Job;
         raise;
   end Process_Memory;

   function Process_Global
     (Config : Dasyure_Server_Config.Server_Config) return Natural
   is
      Count : Natural := 0;
   begin
      --  A one-shot run from the command line is not a thread, so it
      --  does the three folders where work happens, in turn.
      for Folder in Dasyure_Spool_Helpers.V2_Ready
                 .. Dasyure_Spool_Helpers.V2_Audience_3
      loop
         if not (Folder in Dasyure_Spool_Helpers.V2_Scheduling) then
            Count := Count + Process_Global (Config, Folder);
         end if;
      end loop;
      return Count;
   end Process_Global;

   function Reconcile_Automatic_Blocks
     (Config    : Dasyure_Server_Config.Server_Config;
      Max_Hosts : Natural := 25) return Natural
   is
      Base      : constant String := To_String (Config.Basedir);
      Enqueued  : Natural := 0;
      Visited   : Natural := 0;

      procedure Ask_And_Sever (Host : String) is
      begin
         if Dasyure_Queue_Publisher.Publish_Instance_Policy_Probe
           (Base, Host)
         then
            Enqueued := Enqueued + 1;
         end if;
      end Ask_And_Sever;
   begin
      Dasyure_Storage.Map_Instances_In_Automatic_State
        (Base,
         Dasyure_Instance_Auto_Block.Blocked_Automatically,
         Max_Hosts,
         Visited,
         Ask_And_Sever'Access);

      --  Marked whatever the pass found, empty list included: the point
      --  of the mark is when we last looked, and without it the sweep
      --  would run on every cycle of the loop instead of once a day.
      Dasyure_Instance_Auto_Block.Note_Sweep
        (Base, Dasyure_Instance_Auto_Block.Blocked_Automatically);

      if Visited > 0 then
         Dasyure_Log.Info_XULF
           (Context => "instance_policy.reconcile",
            Event   => "automatic-blocks-swept",
            Reason  => "daily-sweep",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 1,
            Site    => "xulf-2f6c1d84-9b05-4d3e-a7c1-5e0b28d4f913",
            Extra   =>
              Dasyure_Log.Field ("visited", Visited)
              & Dasyure_Log.Field ("probes-enqueued", Enqueued)
              & Dasyure_Log.Field ("limit", Max_Hosts),
            Required_Fields => "visited,probes-enqueued,limit");
      end if;

      return Enqueued;
   end Reconcile_Automatic_Blocks;


   function Process_User_Internal
     (Config  : Dasyure_Server_Config.Server_Config;
      UID     : String;
      Folder  : Dasyure_Spool_Helpers.V2_Worker_Folder)
      return Natural;

   function Process_Users_Internal
     (Config     : Dasyure_Server_Config.Server_Config;
      User_Count : out Natural;
      Folder     : Dasyure_Spool_Helpers.V2_Worker_Folder)
      return Natural
   is
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Search : Dasyure_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Directory => True, others => False];
      Count : Natural := 0;
      Search_Open : Boolean := False;
   begin
      User_Count := 0;
      --  Audience's doors hold global controls only: no user partition
      --  is listed for them (doc/audience.md).
      if Folder in Dasyure_Spool_Helpers.V2_Audience_State then
         return 0;
      end if;
      if Dasyure_FS.Exists (User_Root) then
         Dasyure_FS.Start_Search (Search, User_Root, "*", Filter);
         Search_Open := True;
         while Dasyure_FS.More_Entries (Search) loop
            Dasyure_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               UID : constant String :=
                 Ada.Directories.Simple_Name (Dir_Entry);
            begin
               if UID /= "." and then UID /= ".." then
                  User_Count := User_Count + 1;
                  Count := Count + Process_User_Internal
                    (Config, UID, Folder);
               end if;
            end;
         end loop;
         Dasyure_FS.End_Search (Search);
         Search_Open := False;
      end if;
      return Count;
   exception
      when Error : others =>
         if Search_Open then
            Dasyure_FS.End_Search (Search);
         end if;
         Dasyure_Log.Error_XULF
           (Context => "queue.worker",
            Event   => "users-failed",
            Reason  => "process-users-exception",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 8537,
            Extra   =>
              Dasyure_Log.Field ("action", "process-users")
              & Dasyure_Log.Field ("basedir", To_String (Config.Basedir))
              & Dasyure_Log.Field ("user-root", User_Root)
              & Dasyure_Log.Field ("user-count", Integer (User_Count))
              & Dasyure_Log.Field
                ("processed-count", Integer (Count))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "true"));
         return Count;
   end Process_Users_Internal;

   function Process_Users
     (Config  : Dasyure_Server_Config.Server_Config;
      Folder  : Dasyure_Spool_Helpers.V2_Worker_Folder)
      return Natural
   is
      User_Count : Natural := 0;
      Count : constant Natural :=
        Process_Users_Internal (Config, User_Count, Folder);
   begin
      Dasyure_Log.Debug_XULF
        (Context => "queue.worker",
         Event   => "users-summary",
         Reason  => "process-users-complete",
         File    => "src/activitypub/dasyure_queue.adb",
         Line    => 8510,
         Site    => "xulf-0664d13f-aa1a-4107-924f-ae07963e0992",
         Extra   =>
           Dasyure_Log.Field ("action", "process-users")
           & Dasyure_Log.Field ("basedir", To_String (Config.Basedir))
           & Dasyure_Log.Field ("user-count", Integer (User_Count))
           & Dasyure_Log.Field ("processed-count", Integer (Count))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,basedir,user-count,processed-count,retry");
      return Count;
   end Process_Users;

   function Process_Users
     (Config : Dasyure_Server_Config.Server_Config) return Natural
   is
      Count : Natural := 0;
   begin
      for Folder in Dasyure_Spool_Helpers.V2_Ready
                 .. Dasyure_Spool_Helpers.V2_Audience_3
      loop
         if not (Folder in Dasyure_Spool_Helpers.V2_Scheduling) then
            Count := Count + Process_Users (Config, Folder);
         end if;
      end loop;
      return Count;
   end Process_Users;

   function Process_All
     (Config : Dasyure_Server_Config.Server_Config) return Natural
   is
      User_Count : Natural := 0;
      User_Processed : constant Natural :=
        Process_Users_Internal
          (Config, User_Count, Dasyure_Spool_Helpers.V2_Ready);
      Global_Count : constant Natural :=
        Process_Global
          (Config, Dasyure_Spool_Helpers.V2_Ready);
      Count : constant Natural := User_Processed + Global_Count;
   begin
      Dasyure_Log.Debug_XULF
        (Context => "queue.worker",
         Event   => "all-summary",
         Reason  => "process-all-complete",
         File    => "src/activitypub/dasyure_queue.adb",
         Line    => 8510,
         Site    => "xulf-f33221b5-9c45-40bc-8a0d-3102b7874697",
         Extra   =>
           Dasyure_Log.Field ("action", "process-all")
           & Dasyure_Log.Field ("basedir", To_String (Config.Basedir))
           & Dasyure_Log.Field ("user-count", Integer (User_Count))
           & Dasyure_Log.Field
             ("user-processed-count", Integer (User_Processed))
           & Dasyure_Log.Field ("processed-count", Integer (Count))
           & Dasyure_Log.Field ("global-count", Integer (Global_Count))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,basedir,user-count,user-processed-count,processed-count,"
           & "global-count,retry");
      return Count;
   end Process_All;

   function Process_User_Internal
     (Config  : Dasyure_Server_Config.Server_Config;
      UID     : String;
      Folder  : Dasyure_Spool_Helpers.V2_Worker_Folder)
      return Natural
   is
      User : Dasyure_Storage.User;
   begin
      if not Dasyure_Storage.Open_User (Config, UID, User) then
         Dasyure_Log.Debug_XULF
           (Context => "queue.worker",
            Event   => "user-skipped",
            Reason  => "unknown-user",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 8564,
            Site    => "xulf-1e96182f-e6d5-4ddd-9fb9-fb8e0a8f7ac2",
            Extra   =>
              Dasyure_Log.Field ("action", "skip-user")
              & Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field ("queue-dir", "n/a")
              & Dasyure_Log.Field ("processed-count", 0)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,queue-dir,processed-count,retry");
         return 0;
      end if;

      declare
         Queue_Dir : constant String :=
           Ada.Directories.Compose (To_String (User.Basedir), "queue");
         Queue_Exists : constant Boolean :=
           Dasyure_FS.Exists (Queue_Dir);
         Count : Natural :=
           Process_Durable_Partition
             (Config,
              Dasyure_Spool_Envelope_Helpers.User_Scope,
              UID,
              True,
              User,
              Folder);
      begin
         Count := Count + Process_Durable_Partition
           (Config,
            Dasyure_Spool_Envelope_Helpers.User_Scope,
            UID,
            True,
            User,
            Folder,
            Is_Local => True,
            Timeline => Dasyure_Spool_Helpers.V2_Local_Home);
         Count := Count + Process_Durable_Partition
           (Config,
            Dasyure_Spool_Envelope_Helpers.User_Scope,
            UID,
            True,
            User,
            Folder,
            Is_Local => True,
            Timeline => Dasyure_Spool_Helpers.V2_Local_Notifications);
         Count := Count + Process_Durable_Partition
           (Config,
            Dasyure_Spool_Envelope_Helpers.User_Scope,
            UID,
            True,
            User,
            Folder,
            Is_Local => True,
            Timeline => Dasyure_Spool_Helpers.V2_Local_Groups);
         Count := Count + Process_Durable_Partition
           (Config,
            Dasyure_Spool_Envelope_Helpers.User_Scope,
            UID,
            True,
            User,
            Folder,
            Is_Local => True,
            Timeline => Dasyure_Spool_Helpers.V2_Local_Authored);

         Dasyure_Log.Debug_XULF
           (Context => "queue.worker",
            Event   => "user-summary",
            Reason  => "user-queue-processed",
            File    => "src/activitypub/dasyure_queue.adb",
            Line    => 8595,
            Site    => "xulf-a4776722-14db-4f23-980c-c6bb2c088706",
            Extra   =>
              Dasyure_Log.Field ("action", "process-user")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("queue-dir", Queue_Dir)
              & Dasyure_Log.Field
                ("queue-exists", (if Queue_Exists then "true" else "false"))
              & Dasyure_Log.Field
                ("processed-count", Integer (Count))
              & Dasyure_Log.Field ("scheduled-checked", "true")
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,queue-dir,queue-exists,processed-count,"
              & "scheduled-checked,retry");
         return Count;
      end;
   end Process_User_Internal;

   function Process_User
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Natural
   is
   begin
      return Process_User_Internal
        (Config, UID, Dasyure_Spool_Helpers.V2_Ready);
   end Process_User;
end Dasyure_Queue;
