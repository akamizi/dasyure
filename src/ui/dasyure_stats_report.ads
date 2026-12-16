with Dasyure_Page;
with Ada.Calendar;

with Dasyure_Memory_Samples;
with Dasyure_Server_Config;

--  The body of the administrator's Stats page: lights first, then the
--  last two days hour by hour, then the tables a light points at.
--  The counts are read when the page is asked for, but what lies on the
--  disk (spool folders, accounts, instances) is counted by Count_Disk.
package Dasyure_Stats_Report is

   type Light is (Green, Yellow, Red, Unknown);

   --  The thresholds, one per light, so the selftest and the page agree.
   function Inbound_Light (Last_Hour : Natural; Average : Float) return Light;
   function Errors_Light (This_Hour : Natural) return Light;
   function Waiting_Light (Oldest_Seconds : Duration) return Light;
   function Outbound_Light
     (Delivered, Failed : Natural; Failing_Hosts : Natural) return Light;
   function Duplicates_Light (Inbound, Duplicates : Natural) return Light;
   function Disk_Light (Free_Percent : Float) return Light;
   function Stale_Light (Stale_Users : Natural) return Light;

   --  The Memory chart: heap in use, VmRSS and RssAnon over the same 48
   --  hours as the other charts, a line broken where a sample is missing
   --  and a dashed mark where the process started.
   function Memory_Chart
     (Samples : Dasyure_Memory_Samples.Snapshot;
      Now     : Ada.Calendar.Time) return String;

   --  Counts the spool's folders, the accounts and the instances on the
   --  disk, seconds over NFS, for the page to show: the stats flusher
   --  calls it at start and every five minutes.  Never raises.
   procedure Count_Disk (Config : Dasyure_Server_Config.Server_Config);

   --  The page's body, added to Into on the heap (Dasyure_Page).
   procedure Add_Body_HTML
     (Config : Dasyure_Server_Config.Server_Config;
      Into   : in out Dasyure_Page.Page;
      Now    : Ada.Calendar.Time := Ada.Calendar.Clock);

   --  The "heap in use" row from the newest memory sample ("unknown"
   --  when there is none), so a page load never asks glibc itself.
   function Heap_Row_Of
     (Samples : Dasyure_Memory_Samples.Snapshot) return String;

end Dasyure_Stats_Report;
