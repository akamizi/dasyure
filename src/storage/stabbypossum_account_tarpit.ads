with Stabbypossum_Server_Config;

--  An account held back.  It is a file, tarpit-accounts/<md5 of the
--  actor>, holding the second at which the hold ends; nothing is kept in
--  memory.  An account that makes its follows wait for approval has to
--  answer them: a Follow of ours left without Accept or Reject for three
--  days holds that account for three days, and again at every check for
--  as long as it stays unanswered.  It is a delay, never a block.
package Stabbypossum_Account_Tarpit is

   Hold_Seconds : constant := 3 * 24 * 60 * 60;

   --  Seconds of hold left for the actor whose key signed, or 0.
   function Remaining_Seconds (Base : String; Key_ID : String) return Natural;

   --  Every local user's follows, read off the disk; the accounts that
   --  left one unanswered for Hold_Seconds are held.  Runs with the
   --  six-hourly timeline check.
   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Account_Tarpit;
