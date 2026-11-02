with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Actor is
   --  FEP-844e: what an actor's generator says its server implements.
   --  Only what cannot be told from the objects themselves is listed.
   RFC9421_Capability : constant String :=
     "https://datatracker.ietf.org/doc/html/rfc9421";

   function Actor_JSON
     (User   : Stabbypossum_Storage.User;
      Config : Stabbypossum_Server_Config.Server_Config;
      Viewer_UID : String := "") return String;

   function Handle
     (Request : Stabbypossum_HTTP_Request.Data;
      Config  : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_Actor;
