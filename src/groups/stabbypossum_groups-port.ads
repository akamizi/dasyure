with Native_JSON_Values;

--  What the groups ask of the rest of the server.  The server implements
--  it, one Instance per reader: every question is asked in that reader's
--  name, and the groups never learn where or how anything is stored.
package Stabbypossum_Groups.Port is

   subtype Value is Native_JSON_Values.Value;

   type Instance is interface;

   --  The reader's local id, for the log.
   function Reader_UID (P : Instance) return String is abstract;

   --  A document already in the server's store.
   function Stored_Object
     (P : Instance; ID : String; Object : out Value) return Boolean
   is abstract;

   --  The reader's relations.
   function Is_Following (P : Instance; Actor : String) return Boolean
   is abstract;

   function Followed_Actor
     (P : Instance; Actor : String; Object : out Value) return Boolean
   is abstract;

   --  The actors whose follow was accepted, as an array of ids.
   function Following (P : Instance) return Value is abstract;

   --  The actors that announced Object_ID, as an array of ids.
   function Announcers (P : Instance; Object_ID : String) return Value
   is abstract;

   --  A signed fetch of an actor.  Refused is the remote's 4xx answer;
   --  Unreachable is anything else that is not 2xx, the network included.
   type Fetch_Result is (Fetched, Refused, Unreachable);

   procedure Fetch_Actor
     (P      : Instance;
      Actor  : String;
      Object : out Value;
      Status : out Integer;
      Result : out Fetch_Result)
   is abstract;

   --  The server's proven rule for an actor or object id.
   function Safe_URI (P : Instance; URI : String) return Boolean is abstract;

   --  Whether two URIs name the same host: whose server answers for what.
   function Same_Host (P : Instance; Left, Right : String) return Boolean
   is abstract;

   --  The server's log, in its XULF form.
   type Level is (Debug, Info, Warn, Error);

   procedure Log
     (P               : Instance;
      Severity        : Level;
      Context         : String;
      Event           : String;
      Reason          : String;
      File            : String;
      Line            : Natural;
      Site            : String := "";
      Extra           : String := "";
      Required_Fields : String := "")
   is abstract
   with Pre'Class => Reason'Length > 0;

   function Field (P : Instance; Name, Data : String) return String
   is abstract;

   function Field (P : Instance; Name : String; Data : Integer) return String
   is abstract;

end Stabbypossum_Groups.Port;
