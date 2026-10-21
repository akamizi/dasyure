with Stabbypossum_Server_Config;

--  An account that makes its follows wait for approval has to answer
--  them: a Follow of ours left without Accept or Reject for three days
--  puts a row "unanswered follow" on the page of the user who sent it,
--  three days and three a day.  The row stays until somebody removes it
--  by hand.  It is a delay, never a block.
package Stabbypossum_Account_Tarpit is

   Hold_Seconds : constant := 3 * 24 * 60 * 60;

   --  Every local user's follows, read off the disk; the accounts that
   --  left one unanswered for Hold_Seconds get their row.  Runs with the
   --  six-hourly timeline check.
   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Account_Tarpit;
