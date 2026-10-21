with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Server_Config;
with Stabbypossum_Sweep_Schedule;

--  A row with a maximum of 0 is a block, and a block leaves no follow
--  standing between the two sides, in either direction.  Every night
--  each table is read and what is left under such a row is removed.
--  Removing the row later does not put the follows back: either side
--  can follow again.
package Stabbypossum_Remote_Policy_Follows is

   Every : constant Stabbypossum_Sweep_Schedule.Interval_Seconds :=
     Stabbypossum_Sweep_Schedule.Daily;

   function Seconds_Since_Run
     (Base : String) return Stabbypossum_Sweep_Schedule.Clock_Seconds;

   --  Written before a run starts, so one that dies half way is not
   --  retried in a loop.
   procedure Note_Run (Base : String);

   --  The follows under one row.  UID is "" for a row of the instance
   --  table.  Nothing happens when the row is not a block.
   procedure Sever
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Item   : Stabbypossum_Remote_Policy_Rows.Row);

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Remote_Policy_Follows;
