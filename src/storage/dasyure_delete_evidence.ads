with Dasyure_JSON;

with Dasyure_Delete_Evidence_Helpers;
with Dasyure_Server_Config;

package Dasyure_Delete_Evidence is
   subtype Evidence_State is
     Dasyure_Delete_Evidence_Helpers.Evidence_State;

   Evidence_Absent : constant Evidence_State :=
     Dasyure_Delete_Evidence_Helpers.Evidence_Absent;
   Evidence_Live : constant Evidence_State :=
     Dasyure_Delete_Evidence_Helpers.Evidence_Live;
   Evidence_Deleted : constant Evidence_State :=
     Dasyure_Delete_Evidence_Helpers.Evidence_Deleted;
   Evidence_Lookup_Error : constant Evidence_State :=
     Dasyure_Delete_Evidence_Helpers.Evidence_Lookup_Error;

   procedure Probe
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Object : out Dasyure_JSON.Value;
      State  : out Evidence_State);

   --  Atomically replace a live canonical object with durable ActivityStreams
   --  Tombstone evidence.  The owner and local arrival order are retained so
   --  a retry can authenticate the delete and delayed older work cannot
   --  recreate the object.
   function Mark_Deleted
     (Config       : Dasyure_Server_Config.Server_Config;
      ID           : String;
      Existing     : Dasyure_JSON.Value;
      Owner        : String;
      Deleted_At   : String;
      Mutation_Key : String) return Boolean;

   function Owner_Of (Object : Dasyure_JSON.Value) return String;

   --  A server speaks for its own people and nobody else's: the post has
   --  an id and an owner, both of one origin.  To be asked of whatever
   --  another server gave before it is stored; what it signs or serves is
   --  no evidence of who wrote it otherwise.
   function Owner_Speaks_For (Object : Dasyure_JSON.Value) return Boolean;
end Dasyure_Delete_Evidence;
