with Stabbypossum_JSON;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

--  The one way a remote status becomes a timeline entry.
package Stabbypossum_Status_Projection.Timeline is

   --  Read the author (cache first; signed as Reader, unsigned when Reader
   --  is nobody, as for the federated timeline), build the projection and
   --  name the communities the post is tied to ("via" in the web UI).
   --  An author that cannot be read is no error: the status still shows,
   --  under the last segment of the author's URL.
   function For_Timeline
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Reader    : Stabbypossum_Storage.User;
      Object    : Stabbypossum_JSON.Value;
      Announcer : String := "") return Stabbypossum_JSON.Value;

end Stabbypossum_Status_Projection.Timeline;
