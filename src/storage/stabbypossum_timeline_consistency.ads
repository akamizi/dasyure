with Stabbypossum_Server_Config;
with Stabbypossum_Sweep_Schedule;

--  What a timeline shows has to open.
--
--  An entry can point at a post whose object is no longer stored, or at
--  a post whose author was never fetched -- it reached a timeline boosted
--  by somebody else.  Every six hours the federated timeline, and each
--  reader's Home, groups and notifications, are read the way the API reads them,
--  and what is missing is asked for again: object_request for the post,
--  actor_refresh for its author.  Those wait in deferred while the remote
--  does not answer.
--
--  An entry still broken three days after it was first seen broken is
--  removed, the way the purge removes an entry; one whose post is a
--  Tombstone, or whose author's server has said for good that it is gone,
--  is removed at once.  A notification is removed by the same rules,
--  found by its id among the stored ones: otherwise a post deleted at
--  its origin was asked for again every six hours for ever.
package Stabbypossum_Timeline_Consistency is

   Every : constant Stabbypossum_Sweep_Schedule.Interval_Seconds :=
     6 * 60 * 60;

   Grace_Seconds : constant := 3 * 24 * 60 * 60;

   --  Entries read per timeline in one run.
   Max_Per_Timeline : constant := 3_000;

   function Seconds_Since_Run
     (Base : String) return Stabbypossum_Sweep_Schedule.Clock_Seconds;

   --  Written before a run starts, so one that dies half way is not
   --  retried in a loop.
   procedure Note_Run (Base : String);

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Timeline_Consistency;
