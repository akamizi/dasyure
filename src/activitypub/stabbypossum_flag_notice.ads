--  A flag set by hand, told to whoever it falls on.  A remote account
--  flagged by a local user gets one direct message from that user; a
--  remote instance flagged by the admin gets one report, a Flag, for its
--  own admin.  Both are sent once, straight away, also to a blocked
--  side: they are the one exception to "nothing reaches a blocked side".
--  A refusal is logged and not retried.  See doc/remote-policy.md,
--  "Telling the other side".
with Stabbypossum_Remote_Policy;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Flag_Notice is

   --  What a flag means, told to the flagged account.  Flagger is the
   --  local user as @name@host, Here this instance's host.
   function Account_Text
     (Target  : String;
      Flagger : String;
      Here    : String;
      Flag    : String;
      Rule    : Stabbypossum_Remote_Policy.Limit) return String;

   --  What a flag means, told to the flagged instance's admin.
   function Instance_Text
     (Here : String;
      Host : String;
      Flag : String;
      Rule : Stabbypossum_Remote_Policy.Limit) return String;

   --  The direct message from User to the account Actor.  True when the
   --  other side took it.
   function Tell_Account
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Flag   : String;
      Rule   : Stabbypossum_Remote_Policy.Limit) return Boolean;

   type Report_Outcome is
     (Reported,       --  their side took it
      Not_Delivered,  --  there was someone to name, but it was not taken
      No_Target);     --  no instance actor and no admin: not ActivityPub

   --  The report on the instance Host, naming their instance actor or,
   --  failing that, the admin their nodeinfo names.  Signed by the local
   --  relay account, or by the admin's when there is no relay.
   function Report_Instance
     (Config : Stabbypossum_Server_Config.Server_Config;
      Host   : String;
      Flag   : String;
      Rule   : Stabbypossum_Remote_Policy.Limit) return Report_Outcome;

   --  The two above, in a task of their own, so a page is never held by
   --  a remote that is slow to answer.  For an instance with nobody to
   --  report to, the task also turns its row into "Not ActivityPub", a
   --  block.  Address is where to ask: what the admin typed, port and all,
   --  or the host.
   procedure Tell_Account_Later
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Flag   : String;
      Rule   : Stabbypossum_Remote_Policy.Limit);

   procedure Report_Instance_Later
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Address : String;
      Host    : String;
      Flag    : String;
      Rule    : Stabbypossum_Remote_Policy.Limit);

end Stabbypossum_Flag_Notice;
