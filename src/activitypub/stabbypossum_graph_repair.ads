with Stabbypossum_JSON;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

--  The follow graph mended where the two ends disagree.  Instances die,
--  come back and lose activities, so one end may hold a follow the other
--  forgot.  Three cases, each tried once per account:
--
--    they write to us as to a follower, and we do not follow them:
--      Stranger_Activities activities addressed to their followers, on
--      Stranger_Days different days, and we send a Follow;
--
--    we follow them, and nothing has come for Silent_Days while their
--    outbox has newer posts: we send the Follow again.
--
--    they follow us, and nothing has come from them for Silent_Days:
--    their end may still hold the follow as asked, so we send the
--    Accept again (one that is already following ignores it).
--
--  Never towards someone the user unfollowed, or who has a standing row
--  on the user's table or on their instance's; a Follow sent here and left unanswered is not a
--  reason for the unanswered-follow tarpit.  Each user can turn it off
--  ("repair_follows").  Everything is files under
--  user/<uid>/graph-repair/, one per account, named by its md5.
package Stabbypossum_Graph_Repair is

   Stranger_Activities : constant := 3;
   Stranger_Days       : constant := 2;
   Silent_Days         : constant := 14;

   function Enabled (User : Stabbypossum_Storage.User) return Boolean;

   --  An activity at User's inbox, refused because it is for nobody
   --  here: counted when it is the shape a follower receives and Key_ID,
   --  the key that signed it, is its actor's.
   procedure Count_Stranger
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value;
      Key_ID  : String);

   --  An activity from an account User follows, or that follows User:
   --  the silence ends.
   procedure Heard
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String);

   --  User unfollowed Actor: never followed again from here.
   procedure Unfollowed
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String);

   --  A Follow of Actor was sent from here.
   function Was_Repaired
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   --  The user unfollowed Actor, or a row stands on them or on their
   --  instance: no follow of Actor is written or sent for the user.
   function Refused
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean;

   --  Actor does not count User among its followers (FEP-8fcf): the
   --  Follow is sent again, once per account as every repair is, when
   --  the user has the repair on.  False when it was not sent.
   function Refollow
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean;

   --  Every local user: the strangers due a Follow, the silent follows
   --  due a check, the silent followers due an Accept.  Runs with the six-hourly timeline check; an outbox is
   --  read at most once a day per account.
   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

   --  For the selftest: the counted days, one "YYYYMMDD" a line.
   function Stranger_Due (Days : String) return Boolean;

end Stabbypossum_Graph_Repair;
