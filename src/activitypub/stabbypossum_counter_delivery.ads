with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Server_Config;

--  Producers of counter deltas.  A Like, Announce, reply or their undo is
--  delivered to every materialized status entry of the same canonical
--  object as one idempotent local-delivery child per timeline: the federated
--  timeline plus home/authored/blog of every local user that holds the
--  entry.  Members are "@user@host" handles (or the actor URL when the actor
--  is not cached), so the reader derives favourited/reblogged from
--  membership and the counts from the array lengths.
package Stabbypossum_Counter_Delivery is
   subtype Counter_Delta_Kind is
     Stabbypossum_Local_Delivery_Helpers.Counter_Delta_Kind;

   --  "@preferredUsername@host" for a cached actor; the actor URL otherwise.
   function Handle_Of
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String) return String;

   --  Handle of a local user, as stored in the membership arrays.
   function Local_Handle
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return String;

   --  Publish one delta for Object_ID to every timeline that materializes a
   --  live entry for it.  Returns False only on a durable publication
   --  failure (the caller retries the parent); timelines without the entry
   --  are skipped, since a delta cannot create an entry.
   function Publish
     (Config           : Stabbypossum_Server_Config.Server_Config;
      Parent_Job_ID    : String;
      Parent_Order_Key : String;
      Object_ID        : String;
      Kind             : Counter_Delta_Kind;
      Member           : String) return Boolean;
end Stabbypossum_Counter_Delivery;
