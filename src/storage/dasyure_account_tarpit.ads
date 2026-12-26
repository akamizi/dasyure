with Dasyure_Server_Config;

--  An account that makes its follows wait for approval has to answer
--  them: a Follow of ours left without Accept or Reject for three days
--  puts a Chill row on the page of the user who sent it.  The row stays
--  until the user removes it by hand, and then the same Follow never
--  writes it again.  It is a delay, never a block.
package Dasyure_Account_Tarpit is

   Hold_Seconds : constant := 3 * 24 * 60 * 60;

   --  A Follow of oneself, stored before they were refused, goes away
   --  first, with the row it left.
   --  Every local user's follows, read off the disk; the accounts that
   --  left one unanswered for Hold_Seconds get their row.  Runs with the
   --  six-hourly timeline check.
   procedure Run (Config : Dasyure_Server_Config.Server_Config);

end Dasyure_Account_Tarpit;
