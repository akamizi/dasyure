with Ada.Calendar;
with Stabbypossum_Purge_Backoff;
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

   --  One message of a memory state (ready, local), taken from its
   --  queue, waiting up to Wait for one, and worked.  The number of jobs
   --  done: 0 when none came.
   function Process_Memory
     (Config : Stabbypossum_Server_Config.Server_Config;
      Folder : Stabbypossum_Spool_Helpers.V2_Worker_Folder;
      Wait   : Duration) return Natural;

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

   --  Daily: the instance rows the code wrote are claims about somebody
   --  else's server, and they go stale in silence.  This asks the probe
   --  again for each, and its report writes the row again or
   --  resurrects it.  A row written by hand is never asked about.
   --
   --  Returns the number of probe jobs the spool accepted.
   function Reconcile_Automatic_Blocks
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

   --  FEP-7628: User moves to Target, an actor id ("" means the alias,
   --  as the command line always did), which must name User in its
   --  alsoKnownAs.  The account is marked moved and read-only, its actor
   --  gets movedTo and an Update, and every follower a Move.  Never the
   --  administrator's account, which cannot be retired.
   function Migrate_Account
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Target : String := "") return Boolean;

   --  Days a moved account stays, read-only, before it is deleted and
   --  leaves its tombstone.
   Moved_Account_Days : constant := 45;

   --  Every moved account older than Moved_Account_Days is deleted.
   procedure Retire_Moved_Accounts
     (Config : Stabbypossum_Server_Config.Server_Config);

   --  A row with Purge that is not purged yet: what its account, or every
   --  account of its instance, left here is deleted -- posts the way a
   --  Delete from their server would, every copy in a timeline that shows
   --  one, its actors -- and the row says when.  The spool's terminal is
   --  its retention's.  From the maintenance loop: every minute the rows
   --  of the instance's table and the admin's, and at midnight, system
   --  time, every user's as well (Users).  A row whose run ended
   --  incomplete waits in Backoff, the caller's own, before it is run
   --  again (Stabbypossum_Purge_Backoff); its wait counts from Now, when
   --  the round started.
   --  The actors a post of User's is delivered to, as an array of
   --  their ids: those it is addressed to, its followers for the public
   --  or the followers collection, and for the public the accounts User
   --  follows that are not groups.  For the selftest.
   function Delivery_Recipients
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   --  The federated timeline keeps its newest Federated_Keep entries;
   --  the older leave it by the delete a Delete makes (their posts stay
   --  stored).  Run by the maintenance loop (doc/federated-user.md).
   Federated_Keep : constant := 256;

   procedure Trim_Federated
     (Config : Stabbypossum_Server_Config.Server_Config);

   procedure Run_Purges
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Users   : Boolean;
      Backoff : in out Stabbypossum_Purge_Backoff.State;
      Now     : Ada.Calendar.Time := Ada.Calendar.Clock);

   --  The administrator's "Delete from the server" of a remote post:
   --  nothing of it stays here but a tombstone with its id, its author
   --  and the date, and erased/ keeps it from being written again.  Its
   --  copies leave every timeline, notifications and boosts and quotes
   --  of it too; every user's own copies, and ignored/'s activities that
   --  name it, are removed; the spool's terminal folder drops what names
   --  it at its next sweep.  Nothing is sent to any server.  Complete is
   --  False when a step failed (each one logged at ERR); running it again
   --  does what is left.  A post of this server is not erased (Local):
   --  its author deletes it, and the Delete goes out.
   type Erase_Result is record
      Local    : Boolean := False;
      Complete : Boolean := False;
      Copies   : Natural := 0;
      Ignored  : Natural := 0;
   end record;

   function Erase_Post
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Admin  : String) return Erase_Result;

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
      UID    : String;
      Reason : String := "administrator-request") return Boolean
   with Pre => Reason'Length > 0;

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

   --  Actor no longer follows User: told with a Reject of their Follow
   --  when Tell_Remote, then forgotten.  Not a block: they may follow
   --  again.  False when Actor was not a follower or could not be
   --  forgotten.
   function Remove_Follower
     (User        : Stabbypossum_Storage.User;
      Actor       : String;
      Tell_Remote : Boolean := True) return Boolean;

   --  A block asked for by the reader, from a client or from an
   --  imported list: a row with a maximum of 0 on the reader's table,
   --  "Client Block" unless the caller names another reason, then every
   --  follow between the two ended.
   function Block_Account
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Origin : String := "client") return Boolean;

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

   --  Tells the account that asked, then forgets the request.  Message is
   --  the pending Follow; one without an id is rebuilt from who asked.
   function Reject_Follow_Request
     (User    : Stabbypossum_Storage.User;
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

   --  One entry of a feed, posted by its feed account
   --  (doc/feed-actors.md): unlisted, its url the article, its date the
   --  entry's when one is given (RFC 3339, UTC), sensitive when the feed
   --  is.  No webmention: the article's site is not told.  ID is the new
   --  post's id.
   function Feed_Note_Command
     (Config      : Stabbypossum_Server_Config.Server_Config;
      User        : Stabbypossum_Storage.User;
      Content     : String;
      Article     : String;
      Published   : String;
      Lang        : String;
      Attachments : String;
      Sensitive   : Boolean;
      ID          : out Stabbypossum_Storage.Text) return Boolean;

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

   --  A content warning: the title of a new post for a community (a
   --  Page), since Lemmy shows summary + sensitive as NSFW; elsewhere
   --  summary + sensitive.
   procedure Set_Content_Warning
     (Note : in out Stabbypossum_JSON.Value; Warning : String);
end Stabbypossum_Queue;
