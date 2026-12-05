with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

--  Two instance rules, set by the administrator on the Retention page,
--  each 0 (off) by default, each checked by its own job once a day:
--
--    Inactivity          an account whose last post (a reply too, not a
--                        boost) is more than Days old is removed.  Counted
--                        from the latest of its creation, its last post and
--                        the day the rule was switched on.
--    Incomplete_Profile  an account that Days after its creation still has
--                        no name of its own, no bio or no avatar is removed.
--
--  Removal is Delete_Local_User, the Users page's Delete.  The
--  administrator's account and relay are never removed.
package Stabbypossum_Account_Expiry is

   type Rule is (Inactivity, Incomplete_Profile);

   Max_Days : constant := 36_500;

   --  0 when the rule is off.
   function Days (Config : Stabbypossum_Server_Config.Server_Config;
                  Which  : Rule) return Natural;

   --  0 switches the rule off.  A rule already on keeps the day it was
   --  switched on.
   function Save (Config : Stabbypossum_Server_Config.Server_Config;
                  Which  : Rule;
                  Value  : Natural) return Boolean
   with Pre => Value <= Max_Days;

   --  The user published a post now.
   procedure Note_Post (User : Stabbypossum_Storage.User);

   --  Each rule whose day has come: called from the queue loop.
   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Account_Expiry;
