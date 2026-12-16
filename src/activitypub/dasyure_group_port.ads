with Dasyure_Groups.Port;
with Dasyure_Server_Config;
with Dasyure_Storage;

--  The server's side of Dasyure_Groups.Port: storage, signed fetches and
--  the log, asked in one reader's name.
package Dasyure_Group_Port is
   subtype Value is Dasyure_Groups.Port.Value;

   type Reader is new Dasyure_Groups.Port.Instance with private;

   function For_Reader
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User) return Reader;

   overriding function Reader_UID (P : Reader) return String;

   overriding function Stored_Object
     (P : Reader; ID : String; Object : out Value) return Boolean;

   overriding function Is_Following (P : Reader; Actor : String) return Boolean;

   overriding function Followed_Actor
     (P : Reader; Actor : String; Object : out Value) return Boolean;

   overriding function Following (P : Reader) return Value;

   overriding function Announcers (P : Reader; Object_ID : String) return Value;

   overriding procedure Fetch_Actor
     (P      : Reader;
      Actor  : String;
      Object : out Value;
      Status : out Integer;
      Result : out Dasyure_Groups.Port.Fetch_Result);

   overriding function Safe_URI (P : Reader; URI : String) return Boolean;

   overriding function Same_Host
     (P : Reader; Left, Right : String) return Boolean;

   overriding procedure Log
     (P               : Reader;
      Severity        : Dasyure_Groups.Port.Level;
      Context         : String;
      Event           : String;
      Reason          : String;
      File            : String;
      Line            : Natural;
      Site            : String := "";
      Extra           : String := "";
      Required_Fields : String := "");

   overriding function Field (P : Reader; Name, Data : String) return String;

   overriding function Field
     (P : Reader; Name : String; Data : Integer) return String;

private
   type Reader is new Dasyure_Groups.Port.Instance with record
      Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
   end record;
end Dasyure_Group_Port;
