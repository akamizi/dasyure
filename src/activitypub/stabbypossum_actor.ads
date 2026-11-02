with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Actor is
   --  FEP-844e: what an actor's generator says its server implements.
   --  Only what cannot be told from the objects themselves is listed.
   RFC9421_Capability : constant String :=
     "https://datatracker.ietf.org/doc/html/rfc9421";

   --  The instance's own Application (FEP-2677, FEP-d556, FEP-844e):
   --  an actor that only says what this server implements.  It has the
   --  shared inbox and an empty outbox, no key and no followers; reports
   --  sent to it end where every report here ends.  At /actor, unless a
   --  local account already has that name: then "" and nothing is served
   --  or linked.
   function Application_URL
     (Config : Stabbypossum_Server_Config.Server_Config) return String;

   function Application_JSON
     (Config : Stabbypossum_Server_Config.Server_Config) return String;

   function Application_Outbox_JSON
     (Config : Stabbypossum_Server_Config.Server_Config) return String;

   function Actor_JSON
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      Viewer_UID : String := "") return String;

   function Handle
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_Actor;
