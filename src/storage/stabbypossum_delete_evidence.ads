with Stabbypossum_JSON;

with Stabbypossum_Delete_Evidence_Helpers;
with Stabbypossum_Server_Config;

package Stabbypossum_Delete_Evidence is
   subtype Evidence_State is
     Stabbypossum_Delete_Evidence_Helpers.Evidence_State;

   Evidence_Absent : constant Evidence_State :=
     Stabbypossum_Delete_Evidence_Helpers.Evidence_Absent;
   Evidence_Live : constant Evidence_State :=
     Stabbypossum_Delete_Evidence_Helpers.Evidence_Live;
   Evidence_Deleted : constant Evidence_State :=
     Stabbypossum_Delete_Evidence_Helpers.Evidence_Deleted;
   Evidence_Lookup_Error : constant Evidence_State :=
     Stabbypossum_Delete_Evidence_Helpers.Evidence_Lookup_Error;

   procedure Probe
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : out Stabbypossum_JSON.Value;
      State  : out Evidence_State);

   --  Atomically replace a live canonical object with durable ActivityStreams
   --  Tombstone evidence.  The owner and local arrival order are retained so
   --  a retry can authenticate the delete and delayed older work cannot
   --  recreate the object.
   function Mark_Deleted
     (Config       : Stabbypossum_Server_Config.Server_Config;
      ID           : String;
      Existing     : Stabbypossum_JSON.Value;
      Owner        : String;
      Deleted_At   : String;
      Mutation_Key : String) return Boolean;

   function Owner_Of (Object : Stabbypossum_JSON.Value) return String;
end Stabbypossum_Delete_Evidence;
