with Stabbypossum_JSON;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

--  FEP-8fcf, received: a delivery may carry a Collection-Synchronization
--  header, the digest of the sender's followers who live here.  When it
--  differs from what this server holds, the list behind the header's url
--  is read and the follows here are mended:
--
--    a user here follows them, they do not count the user: the follow is
--      sent again once when the user has the graph repair on, and is
--      forgotten otherwise;
--    they count a user here who does not follow them: the follow is
--      written back here, never undone there, since a server that lost
--      its files would otherwise unfollow everybody; nothing when the
--      user unfollowed them or a row stands on them;
--    a Follow of ours still waiting is in their list: it is accepted.
--
--  The header is noted at the inbox, one file per sender under
--  followers-sync/, and read by the queue loop; a sender's list is read
--  at most once an hour.
--
--  Sent: every Create to a user's followers carries the header for the
--  followers on the receiving server, and the list behind it answers
--  only a signed request from that server.  The follower ids are kept
--  in memory per user, read again when the followers folder changes.
package Stabbypossum_Followers_Sync is

   --  A delivery whose signature was verified as Signer's, the actor
   --  that owns the key: its header, when it has one inside the
   --  signature, is noted.
   procedure Note
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Request : Stabbypossum_JSON.Value;
      Signer  : String);

   --  The noted headers, from the queue loop; at most once a minute.
   procedure Run (Config : Stabbypossum_Server_Config.Server_Config);

   --  Sent: the header for a delivery of Message to Inbox, "" when
   --  Message is not a Create addressed to User's followers or none of
   --  them lives on Inbox's server.
   function Header_For
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value;
      Inbox   : String) return String;

   --  What <actor>/followers_synchronization answers Signer, whose
   --  signature was verified: User's followers on Signer's server, and
   --  nobody else.
   function Partial_Collection
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Signer : String) return String;

   --  The digest of a list of actor ids, one a line: the SHA256 of each,
   --  xored, in lowercase hex.  For the selftest and for the sender.
   function Digest (IDs : String) return String;

end Stabbypossum_Followers_Sync;
