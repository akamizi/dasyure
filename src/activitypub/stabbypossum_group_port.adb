with Ada.Strings.Unbounded;

with Stabbypossum_ActivityPub_Helpers;
with Stabbypossum_Log;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_URL_Helpers;

package body Stabbypossum_Group_Port is

   function For_Reader
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Reader is
     ((Config => Config, User => User));

   overriding function Reader_UID (P : Reader) return String is
     (Ada.Strings.Unbounded.To_String (P.User.UID));

   overriding function Stored_Object
     (P : Reader; ID : String; Object : out Value) return Boolean is
   begin
      return Stabbypossum_Storage.Get_Object (P.Config, ID, Object);
   end Stored_Object;

   overriding function Is_Following (P : Reader; Actor : String) return Boolean is
     (Stabbypossum_Storage.Is_Following (P.User, Actor));

   overriding function Followed_Actor
     (P : Reader; Actor : String; Object : out Value) return Boolean is
   begin
      return Stabbypossum_Storage.Get_Following_Actor (P.User, Actor, Object);
   end Followed_Actor;

   overriding function Following (P : Reader) return Value is
     (Stabbypossum_Storage.Contact_List (P.User, "following"));

   overriding function Announcers (P : Reader; Object_ID : String) return Value is
     (Stabbypossum_Storage.Object_Announces (P.Config, Object_ID));

   overriding procedure Fetch_Actor
     (P      : Reader;
      Actor  : String;
      Object : out Value;
      Status : out Integer;
      Result : out Stabbypossum_Groups.Port.Fetch_Result) is
   begin
      Status := Stabbypossum_S2S_HTTP.Actor_Request (P.Config, P.User, Actor, Object);
      Result :=
        (if Status in 200 .. 299 then Stabbypossum_Groups.Port.Fetched
         elsif Status in 400 .. 499 then Stabbypossum_Groups.Port.Refused
         else Stabbypossum_Groups.Port.Unreachable);
   end Fetch_Actor;

   overriding function Safe_URI (P : Reader; URI : String) return Boolean is
     (Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI (URI));

   overriding function Same_Host
     (P : Reader; Left, Right : String) return Boolean is
     (Stabbypossum_URL_Helpers.Host_Part (Left) /= ""
      and then Stabbypossum_URL_Helpers.Host_Part (Left) =
        Stabbypossum_URL_Helpers.Host_Part (Right));

   overriding procedure Log
     (P               : Reader;
      Severity        : Stabbypossum_Groups.Port.Level;
      Context         : String;
      Event           : String;
      Reason          : String;
      File            : String;
      Line            : Natural;
      Site            : String := "";
      Extra           : String := "";
      Required_Fields : String := "")
   is
      pragma Unreferenced (P);
   begin
      case Severity is
         when Stabbypossum_Groups.Port.Debug =>
            Stabbypossum_Log.Debug_XULF
              (Context, Event, Reason, File, Line, Site, Extra, Required_Fields);
         when Stabbypossum_Groups.Port.Info =>
            Stabbypossum_Log.Info_XULF
              (Context, Event, Reason, File, Line, Site, Extra, Required_Fields);
         when Stabbypossum_Groups.Port.Warn =>
            Stabbypossum_Log.Warn_XULF
              (Context, Event, Reason, File, Line, Site, Extra, Required_Fields);
         when Stabbypossum_Groups.Port.Error =>
            Stabbypossum_Log.Error_XULF
              (Context, Event, Reason, File, Line, Site, Extra, Required_Fields);
      end case;
   end Log;

   overriding function Field (P : Reader; Name, Data : String) return String is
     (Stabbypossum_Log.Field (Name, Data));

   overriding function Field
     (P : Reader; Name : String; Data : Integer) return String is
     (Stabbypossum_Log.Field (Name, Data));

end Stabbypossum_Group_Port;
