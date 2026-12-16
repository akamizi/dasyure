with Dasyure_JSON;
with Dasyure_Server_Config;
with Dasyure_Storage;

--  The one way a remote status becomes a timeline entry.
package Dasyure_Status_Projection.Timeline is

   --  Read the author (cache first; signed as Reader, unsigned when Reader
   --  is nobody, as for the federated timeline), build the projection and
   --  name the communities the post is tied to ("via" in the web UI).
   --  An author that cannot be read is no error: the status still shows,
   --  under the last segment of the author's URL.
   function For_Timeline
     (Config    : Dasyure_Server_Config.Server_Config;
      Reader    : Dasyure_Storage.User;
      Object    : Dasyure_JSON.Value;
      Announcer : String := "") return Dasyure_JSON.Value;

end Dasyure_Status_Projection.Timeline;
