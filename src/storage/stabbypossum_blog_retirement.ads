with Stabbypossum_Server_Config;

--  The blog was removed on 2026-10-11.  What it left on the disk has no
--  code path any more: the per-user blog partitions of the spool
--  (p-l-u-<uid>-b) and each user's blog articles and blog timeline.  This
--  removes them at start, before the spool is activated; finding nothing,
--  it does nothing.  A blog_transform job still queued is not handled
--  here: its kind no longer decodes, and the spool's startup scan moves
--  every control that does not decode to terminal.
package Stabbypossum_Blog_Retirement is

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Blog_Retirement;
