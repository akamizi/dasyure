--  Maintenance runs beside the spool, never inside one of its states.
--
--  The purge job -- terminal's retention and Stabbypossum_Storage.
--  Purge_All, the timelines of every account -- took 23 minutes of CPU
--  in production, and run as a job of ready it held every delivery for
--  as long.  A purge job in the spool now only asks for a purge and
--  ends at once; the Runner, one task of its own started by the server,
--  does the work.  Asks made while a purge runs, or before it starts,
--  are one more purge, not one each.

with Stabbypossum_Server_Config;

package Stabbypossum_Maintenance is

   --  Never waits: sets the request and returns.
   procedure Request_Purge (Config : Stabbypossum_Server_Config.Server_Config);

   --  For the selftest: whether a purge is asked and not yet taken.
   function Purge_Pending return Boolean;

   --  The one task that purges; a server starts one.
   task type Runner;

end Stabbypossum_Maintenance;
