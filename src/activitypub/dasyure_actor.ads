with Dasyure_HTTP_Response;
with Dasyure_HTTP_Request;

with Dasyure_Server_Config;
with Dasyure_Storage;

package Dasyure_Actor is
   --  FEP-844e: what an actor's generator says its server implements.
   --  Only what cannot be told from the objects themselves is listed.
   RFC9421_Capability : constant String :=
     "https://datatracker.ietf.org/doc/html/rfc9421";

   --  The instance's own Application (FEP-2677, FEP-d556, FEP-844e):
   --  an actor that says what this server implements and signs what the
   --  server asks on nobody's behalf.  It has the shared inbox, an empty
   --  outbox, the instance's key and no followers; reports sent to it end
   --  where every report here ends.  At /actor, unless a local account
   --  already has that name: then "" and nothing is served or linked.
   function Application_URL
     (Config : Dasyure_Server_Config.Server_Config) return String;

   --  The Application as a signer: True, with Signer, when it is served
   --  and the instance's key is there.
   function Application_Signer
     (Config : Dasyure_Server_Config.Server_Config;
      Signer : out Dasyure_Storage.User) return Boolean;

   function Application_JSON
     (Config : Dasyure_Server_Config.Server_Config) return String;

   function Application_Outbox_JSON
     (Config : Dasyure_Server_Config.Server_Config) return String;

   --  How many contacts a folder of them (followers/, following/) holds:
   --  its *.json files except the _a.json companions.  0 when the folder
   --  is missing or cannot be listed.
   function JSON_File_Count (Dir : String) return Natural;

   function Actor_JSON
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Viewer_UID : String := "") return String;

   --  The actor reduced to what checks a signature from it: what an
   --  unsigned GET gets under authorized fetch.
   function Key_Only_JSON
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config) return String;

   function Handle
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data;
end Dasyure_Actor;
