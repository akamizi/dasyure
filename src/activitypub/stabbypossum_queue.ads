with Ada.Calendar;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Storage;
with Stabbypossum_JSON;

package Stabbypossum_Queue is
   type Inbound_Preflight_Result is
     (Inbound_Accept, Inbound_Reject, Inbound_Transient);

   --  This is the synchronous boundary behind a successful inbox response.
   --  Accept means that the durable worker has at least one readable timeline
   --  destination or one applicable protocol-state destination.
   function Inbound_Preflight
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Message : Stabbypossum_JSON.Value;
      Target_UID : String := "") return Inbound_Preflight_Result;

   function Parse_ISO_UTC (Value : String) return Ada.Calendar.Time;

   function Process_Global
     (Config : Stabbypossum_Server_Config.Server_Config) return Natural;

   --  One folder, one worker: the caller names the folder this pass
   --  reads, and it reads no other.
   function Process_Global
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Folder  : Stabbypossum_Spool_Helpers.V2_Worker_Folder)
      return Natural;

   function Process_Users
     (Config : Stabbypossum_Server_Config.Server_Config) return Natural;

   function Process_Users
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Folder  : Stabbypossum_Spool_Helpers.V2_Worker_Folder)
      return Natural;

   function Process_All
     (Config : Stabbypossum_Server_Config.Server_Config) return Natural;

   --  The two automatic instance lists are claims about somebody else's
   --  server, and they go stale in silence: an instance that stops
   --  blocking us never tells us so.  These ask the probes again and
   --  let the answer move the entry, so what an administrator sees is
   --  what is true now rather than what was true when it was written.
   --
   --  Neither decides anything.  Both publish the probe job that
   --  already exists, and its report goes through the one function that
   --  turns a probe into a state change, in both directions: an
   --  automatic block whose probes come back clear is lifted, one that
   --  has gone quiet becomes opaque, an opaque instance that answers
   --  again leaves that list for whichever state it has earned.
   --
   --  Neither ever touches a manual nuke.  Reaching one meant every
   --  automatic tool had failed and the operator had to act, and
   --  nothing automatic may undo that.
   --
   --  Returns the number of probe jobs the spool accepted.

   --  Daily: an automatic block answers the probes by construction --
   --  an instance that does not answer is opaque instead -- so there is
   --  always something to ask, and the answer can change any day.
   --
   --  This is also where the severing is kept true: while an instance
   --  is blocked, no follow in either direction with that host may
   --  survive.  Done here rather than once at the moment of blocking so
   --  that a severing interrupted half way is finished the next day.
   function Reconcile_Automatic_Blocks
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Max_Hosts : Natural := 25) return Natural;

   --  Weekly: an opaque instance answers nothing, so asking it often
   --  buys nothing and costs three requests each time.  What changes
   --  for these is rare -- somebody fixing their server -- and a week
   --  is soon enough to notice.
   function Reconcile_Opaque_Instances
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Max_Hosts : Natural := 25) return Natural;

   function Process_User
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return Natural;

   procedure RSS_Poll_Hashtags
     (Config : Stabbypossum_Server_Config.Server_Config);

   function Verify_Links
     (User : Stabbypossum_Storage.User) return Boolean;

   function Enqueue_Actor_Update
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Boolean;

   function Migrate_Account
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Boolean;

   function Repair_Following
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Boolean;

   function Resettle_Contacts
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Boolean;

   function Ping_Actor
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean;

   function Follow_Actor
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean;

   --  Actor's follow of User accepted once more, the Accept rebuilt from
   --  who asked and who was asked: for an end that lost the first one.
   function Accept_Follower
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean;

   --  Remove a local account, for good.
   --
   --  Three things in order, and the order is the point.  First the
   --  remote side is told: every follow this account made is undone
   --  and federated, because an instance that is never told goes on
   --  believing a dead account still follows it.  Then the tombstone,
   --  which outlives the account and is what stops the name being
   --  handed to somebody else.  Then the account leaves user/ in one
   --  rename, and only then is the tree removed.
   --
   --  The rename is not decoration.  Delete_Tree is not atomic, and a
   --  deletion that fails halfway used to leave a half-erased account
   --  still listed and still answering.  Moved aside first, the
   --  account is gone the instant the rename returns, and the removal
   --  that follows can fail and be retried without anybody ever seeing
   --  a corpse.
   --
   --  And it is a removal, not an archive.  Keeping the files under
   --  another name would mean there is no way to leave this instance,
   --  which is not a safety net -- it is the absence of one.
   function Delete_Local_User
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return Boolean;

   function Unfollow_Actor
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean;

   --  Ends the relationship in both directions, which is what blocking
   --  someone means: we stop following them, they stop following us,
   --  and a follow request from them that was still waiting is dropped.
   --
   --  Both sides are told.  Ours leaves as an Undo of our Follow, theirs
   --  as a Reject of the one they sent, so their server stops believing
   --  it has a relationship it no longer has -- a follower removed in
   --  silence still shows us in their list and wonders why nothing ever
   --  arrives.
   --
   --  Unblocking does not undo any of this: the follow is gone, and
   --  whoever wants it back asks for it again.
   --
   --  Tell_Remote is False when they are the ones who ended it: their
   --  server has already dropped its side, and a delivery to someone
   --  who has just blocked us earns a refusal we would then count
   --  against them.
   procedure Sever_Follows
     (Config      : Stabbypossum_Server_Config.Server_Config;
      User        : Stabbypossum_Storage.User;
      Actor       : String;
      Tell_Remote : Boolean := True);

   --  A block asked for by the reader, from the profile or from an
   --  imported list: recorded, then every follow between the two ended.
   function Block_Account
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean;

   --  Blocking a whole instance ends every relationship with it, for
   --  every local user: the actors of that host leave the following and
   --  the follower lists exactly as a blocked account does.  Nothing is
   --  federated, because deliveries to a blocked instance are discarded
   --  before they leave -- an Undo or a Reject would be queued only to
   --  be thrown away.
   procedure Sever_Instance_Follows
     (Config : Stabbypossum_Server_Config.Server_Config;
      Host   : String);

   function Delete_Status
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Object : Stabbypossum_JSON.Value;
      ID     : String) return Boolean;

   function Authorize_Follow_Request
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Actor   : String;
      Message : Stabbypossum_JSON.Value) return Boolean;

   function Like_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   --  The hate button: federates a Dislike and records the local vote.
   function Dislike_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Undislike_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Unlike_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Emoji_React_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Emoji  : String) return Boolean;

   function Emoji_Unreact_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Emoji  : String) return Boolean;

   function Boost_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Assist_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Unboost_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Question_Command
     (Config       : Stabbypossum_Server_Config.Server_Config;
      User         : Stabbypossum_Storage.User;
      Options_Text : String) return Boolean;

   function Note_Command
     (Config       : Stabbypossum_Server_Config.Server_Config;
      User         : Stabbypossum_Storage.User;
      Content      : String;
      Scope        : String := "public";
      In_Reply_To  : String := "";
      Published    : String := "";
      Lang         : String := "";
      Attachments  : String := "";
      Content_Warning : String := "") return Boolean;

   function Msg_Create
     (User   : Stabbypossum_Storage.User;
      Object : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   function Enqueue_Note_Activity
     (Config              : Stabbypossum_Server_Config.Server_Config;
      User                : Stabbypossum_Storage.User;
      Object              : Stabbypossum_JSON.Value;
      Downstream_Activity : String) return Boolean;

   function Report_To_Admin
     (Config           : Stabbypossum_Server_Config.Server_Config;
      Sender           : Stabbypossum_Storage.User;
      Text             : String;
      Parent_Job_ID    : String := "";
      Parent_Order_Key : String := "") return Boolean;

   --  Publish a verified Webmention as a durable, consumer-ready local
   --  notification.  Source and Target form its stable identity, so an HTTP
   --  retry cannot create a second notification.
   function Notify_Webmention
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Source : String;
      Target : String) return Boolean;

   --  User's notification that Actor was sent a Follow by the graph
   --  repair, and why: "wrote-as-follower" or "silent-follow".
   function Notify_Follow_Repaired
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Why    : String) return Boolean;

   function Pin_Featured
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Unpin_Featured
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Msg_Update
     (User   : Stabbypossum_Storage.User;
      Object : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   function Msg_Update_Note_Content
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Object  : Stabbypossum_JSON.Value;
      Content : String) return Stabbypossum_JSON.Value;

   --  A new post that mentions communities is a post in one of them:
   --  Community, or the first one mentioned when Community is empty.  The
   --  other communities are not addressed: each gets a post of its own.
   --  Group, the group chosen in the web UI, counts as mentioned first,
   --  without its address in the text.  A post in a community is public
   --  whatever the scope: Lemmy refuses any other.
   function Msg_Note
     (Config      : Stabbypossum_Server_Config.Server_Config;
      User        : Stabbypossum_Storage.User;
      Content     : String;
      Scope       : String;
      In_Reply_To : String;
      Published   : String;
      Lang        : String;
      Attachments : String;
      Content_Type : String := "text/markdown";
      Community    : String := "";
      Group        : String := "")
      return Stabbypossum_JSON.Value;

   --  Note made to quote Quoted_ID, an object id: the three names the
   --  quote goes by (FEP-044f, Fedibird, Misskey), a Link tag (FEP-e232)
   --  and, first in the content, "RE: <link>" for software that shows
   --  no quotes.  No QuoteRequest is sent.  Applying it twice changes
   --  nothing more.
   function Msg_Quote
     (Note      : Stabbypossum_JSON.Value;
      Quoted_ID : String) return Stabbypossum_JSON.Value;

   --  The groups User follows, for the web UI's menu:
   --  [{"id": actor URL, "acct": "@name@host"}], sorted by acct.
   function Followed_Group_Choices
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value;

   --  The communities a post mentions, in the order it mentions them: the
   --  Mention tags whose actor is a stored Group.
   function Mentioned_Communities
     (Config : Stabbypossum_Server_Config.Server_Config;
      Note   : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   function Msg_Question
     (Config       : Stabbypossum_Server_Config.Server_Config;
      User         : Stabbypossum_Storage.User;
      Content      : String;
      Options_Text : String;
      End_Seconds  : Natural;
      Multiple     : Boolean := False;
      Attachments  : String := "";
      Content_Type : String := "text/markdown")
      return Stabbypossum_JSON.Value;

   function Question_Voted_By_User
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Object_ID (Value : Stabbypossum_JSON.Value) return String;
end Stabbypossum_Queue;
