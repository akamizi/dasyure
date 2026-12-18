with Dasyure_Local_Delivery;
with Dasyure_Server_Config;

package Dasyure_Local_Purge_Publisher is
   --  Shared by the storage purge (which asks the local worker for a
   --  timeline retention job) and that worker (which turns the expired
   --  entries into local-delivery delete jobs).  Keeping it in its own
   --  package avoids a spec cycle: Dasyure_Local_Delivery withs
   --  Dasyure_Storage.

   --  An object is local when its id starts with this server's Baseurl.
   function Is_Config_Local_ID
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return Boolean;

   --  A valid mutation order key for now.  Existing resolution hands the
   --  local worker the choice of the final key, so callers outside it need
   --  only a shape-valid candidate.
   function Candidate_Order_Key return String;

   function Publish_Purge_Delete
     (Config   : Dasyure_Server_Config.Server_Config;
      UID      : String;
      Timeline : Dasyure_Local_Delivery.Timeline_Kind;
      ID       : String;
      Entry_ID : String := "") return Boolean;
end Dasyure_Local_Purge_Publisher;
