with Dasyure_Server_Config;

--  Once a day every group a local account follows is read again from its
--  server.  What the Groups page says a group allows -- posting, or
--  replies only -- comes from the copy kept with the follow, and that
--  copy was written once, when the follow was sent.  A group that is gone
--  (410) is left.  A ban cannot be seen this way: no server publishes
--  whom it banned, so that is learned only from the Block it sends.
package Dasyure_Group_Refresh is
   procedure Run_Once (Config : Dasyure_Server_Config.Server_Config);
end Dasyure_Group_Refresh;
