with Stabbypossum_JSON;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

--  FEP-f228 and FEP-7458: a thread opened by a user here is read again
--  from the servers it lives on, so the replies that never reached this
--  server show too.
--
--    The post's context is read first, when it names a collection: its
--    items, or the objects of the activities it lists, are the thread.
--    When it names none, the post's replies are read, and theirs, down
--    to three levels.  The posts above it missing here are read too.
--
--    At most 200 posts and 5 pages of each collection, each post read
--    from its own server unless the page that lists it is on that
--    server; one thread at most once every six hours.
--
--  Served: a new post here gets <actor>/c/<id> as its context, the post
--  and its public and unlisted replies in the order they were written.
package Stabbypossum_Thread_Backfill is

   --  From the thread view: the job that reads Object's thread is queued
   --  for User, unless the thread was read in the last six hours.
   procedure Ask
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Object : Stabbypossum_JSON.Value);

   --  The job.  False when a post could not be stored and the job should
   --  be tried again; a server that does not answer is let be.
   function Collect
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   --  The context of a new post of Actor whose id is Post_ID, "" when
   --  Post_ID is not one of Actor's posts.
   function Context_Of (Actor, Post_ID : String) return String;

   --  What <actor>/c/<id> answers, "" when the post is not here, not
   --  public or unlisted, or does not have this context.  Page 0 is the
   --  collection, the others its pages.
   function Collection_JSON
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Actor   : String;
      Post_ID : String;
      Page    : Natural) return String;

   --  The marks older than six hours are removed; from the six-hourly
   --  block.
   procedure Sweep (Config : Stabbypossum_Server_Config.Server_Config);

end Stabbypossum_Thread_Backfill;
