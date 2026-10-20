with Stabbypossum_Server_Config;

with Stabbypossum_Spool_Helpers;

package Stabbypossum_Spool_Retention is
   --  The three final folders, and the only three places in the program
   --  where a payload stops existing.  Each one's thread calls this for
   --  its own folder:
   --
   --    sent       0 days   it has been sent
   --    delivered  0 days   it has been delivered
   --    terminal   N days   it stopped, and is kept to be looked at
   --
   --  Max_Age_Days 0 means delete everything found, which is what the
   --  two successful outcomes want: the folder records that it happened,
   --  the deletion is the separate step that makes a crash between the
   --  two harmless rather than a second delivery.
   function Purge_Folder
     (Config       : Stabbypossum_Server_Config.Server_Config;
      Folder       : Stabbypossum_Spool_Helpers.V2_Final_State;
      Max_Age_Days : Natural) return Boolean;
end Stabbypossum_Spool_Retention;
