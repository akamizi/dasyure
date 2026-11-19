--  Watches the spool's gauges and says, at ERROR, which state stopped
--  moving with work waiting, and what its thread was doing.  It reads
--  atomic cells only: no lock any worker takes, no filesystem call.

with Stabbypossum_Spool_Gauges;

package Stabbypossum_Spool_Watchdog is

   --  Backlog above zero and no progress for this long: stalled.
   Stall_After : constant Duration := 60.0;

   --  How often the gauges are read.
   Period : constant Duration := 5.0;

   --  One verdict, a pure function of what was read, so the selftest
   --  can ask it without waiting a minute.
   function Stalled
     (Backlog         : Natural;
      Seconds_Without : Duration) return Boolean
   is (Backlog > 0 and then Seconds_Without >= Stall_After);

   task type Watchdog is
      entry Start;
   end Watchdog;

   --  For the selftest: the gauge the last alert named, and how many
   --  alerts were raised, since start.  Written by the watchdog task
   --  only.
   --  Seconds since the gauge's thread last moved a message, as of the
   --  watchdog's last look (0 while nothing waits): for the stats page.
   function Quiet_For (Which : Stabbypossum_Spool_Gauges.Gauge) return Natural;

   --  Every Gauge_Line_Every, one INFO line with the memory states'
   --  messages and bytes and the journal's figures.
   Gauge_Line_Every : constant Duration := 300.0;

   function Alerts return Natural;
   function Last_Alert return Stabbypossum_Spool_Gauges.Gauge;

end Stabbypossum_Spool_Watchdog;
