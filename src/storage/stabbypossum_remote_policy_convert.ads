with Stabbypossum_Server_Config;

--  The old stores become rows of the remote policy table.
--
--    user/<uid>/blocked/, muted/      "block", on that user's table
--    user/<uid>/auto-muted/           "block", automatic
--    user/<uid>/limited/              "limited"
--    block/                           "block", on the instance table
--    auto-block/                      "block", automatic
--    opaque-instance/                 "probe failed", 7 days, 10 a day
--
--  Each file becomes its row first and is deleted after; a file whose
--  row cannot be written stays, is logged at ERR and is tried again on
--  the next run.  instance-policy/ (the probe evidence) and
--  instance-policy-pass/ are deleted: they recorded the old system and
--  decide nothing.  Runs at startup, before the server takes anything
--  in, and every night after.
package Stabbypossum_Remote_Policy_Convert is

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Remote_Policy_Convert;
