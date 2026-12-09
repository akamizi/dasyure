with Ada.Calendar;
with Ada.Strings.Unbounded;

with Stabbypossum_JSON;
with Stabbypossum_Object_Keys;

with Stabbypossum_Account_Block_Helpers;
with Stabbypossum_FS_Helpers;
with Stabbypossum_Instance_Auto_Block;
with Stabbypossum_Sweep_Schedule;
with Stabbypossum_Instance_Policy_Helpers;
with Stabbypossum_Server_Config;

package Stabbypossum_Storage is
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type User is record
      UID       : Text;
      Name      : Text;
      Avatar    : Text;
      Header    : Text;
      Bio       : Text;
      Alias     : Text;
      Latitude  : Text;
      Longitude : Text;
      Metadata  : Text;
      Post_Langs : Text;
      --  "Show only posts written in these languages"; "" for all.
      Only_Langs : Text;
      Published : Text;
      Bot       : Boolean := False;
      --  An RSS or Atom feed (doc/feed-actors.md): polled, never logged
      --  into.
      Feed      : Boolean := False;
      Approve_Followers : Boolean := False;
      Show_Contact_Metrics : Boolean := False;
      --  FEP-5feb: other servers may index this account's public posts.
      Indexable : Boolean := False;
      Basedir   : Text;
      Actor     : Text;
      Actor_Alt : Text;
      Public_Key_Pem : Text;
      Passwd_Hash : Text;
      --  FEP-7628: the account this one moved to, and when (unix
      --  seconds); "" and 0 when it did not.
      Moved_To  : Text;
      Moved_At  : Long_Long_Integer := 0;
   end record;

   --  The instance's own key pair, the one its Application signs with:
   --  the secret half in the signing keystore under Instance_Key_ID, the
   --  public half in user/<Instance_Key_ID>/public.pem.  No account can
   --  have that name, a UID has no dot, and a folder without user.json
   --  is no account.
   Instance_Key_ID : constant String := ".instance";

   --  Makes the pair when either half is missing; True when both are
   --  there.
   function Ensure_Instance_Key
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;

   --  The public half, PEM; "" when there is none.
   function Instance_Public_Key
     (Config : Stabbypossum_Server_Config.Server_Config) return String;

   function Open_User
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Result : out User) return Boolean;

   --  Once, at start: the key files an older release wrote while making
   --  a key pair (key.secret.tmp, key.public.tmp) are removed wherever a
   --  kill left them under user/.  The secret half was a private key in
   --  clear.  A file that cannot go is said at ERR and tried again at the
   --  next start.
   procedure Remove_Left_Key_Files
     (Config : Stabbypossum_Server_Config.Server_Config);

   --  Once, at start: the external notification channels (mail, webhook,
   --  ntfy, Telegram) are gone, and what they kept goes with them -- the
   --  account settings in each user.json, the SMTP account and switches
   --  in server.json, the mail sender in instance-profile.json.  A file
   --  that cannot be cleaned is said at ERR and tried again at the next
   --  start.
   procedure Remove_Notification_Channels
     (Config : Stabbypossum_Server_Config.Server_Config);

   --  Every account on this instance, in directory order.  One walk
   --  exported rather than repeated: the landing page has its own
   --  because it renders the entries, and a third copy is how the
   --  three grew apart in the first place.
   procedure For_Each_Local_User
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Process : not null access procedure (UID : String));

   --  How many accounts this instance has.  Directories under user/
   --  that open as a user -- the same thing the landing page lists,
   --  counted rather than rendered, so the two cannot disagree about
   --  who lives here.
   --
   --  Accounts and not activity: every account is a voice that could
   --  be cast, and tying this to recent behaviour would let a quiet
   --  roster lower a threshold that is supposed to describe the size
   --  of the community.
   function Local_User_Count
     (Config : Stabbypossum_Server_Config.Server_Config) return Natural;

   function Set_User_Alias
     (User      : Stabbypossum_Storage.User;
      Alias     : String;
      Alias_Raw : String) return Boolean;

   --  The account moved to Target (an actor id) at Since, unix seconds:
   --  from then on it is read-only towards the federation.
   function Set_User_Moved
     (User   : Stabbypossum_Storage.User;
      Target : String;
      Since  : Long_Long_Integer) return Boolean;

   --  What a moved account still sends: the Move itself, the Update of
   --  its own actor, an Undo, a Delete, a Reject.  Everything else is
   --  dropped where it would be queued.
   function Moved_Allows
     (User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value) return Boolean;

   --  The system user whose Home is the federated timeline: what comes
   --  in for no account here.  Not an account: no user.json, no login,
   --  no actor; its folder is user/federated.  No account can take the
   --  name (doc/federated-user.md).
   Federated_UID : constant String := "federated";

   function Create_User
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : out Text) return Boolean;

   --  Whether UID could be created now: a valid name, no account, no
   --  grave.
   function Name_Available
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return Boolean;

   --  A feed account (doc/feed-actors.md): an account like any other,
   --  with "kind": "feed", "bot": true and no password -- nobody logs
   --  into it.  Fields, an object, is written into its user.json.
   function Create_Feed_User
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Fields : Stabbypossum_JSON.Value) return Boolean;

   --  Fields, an object, written into User's user.json; the rest kept.
   function Set_User_Fields
     (User   : Stabbypossum_Storage.User;
      Fields : Stabbypossum_JSON.Value) return Boolean;

   function Create_User_With_Password
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String) return Boolean;

   function Initialize_Server
     (Basedir     : String;
      Address     : String;
      Port        : Natural;
      Host        : String;
      Prefix      : String;
      Admin_Email : String) return Boolean;

   function Upgrade_Server
     (Basedir : String;
      Error   : out Text) return Boolean;

   function Bootstrap_Signing_Keystore
     (Basedir : String;
      Error   : out Text) return Boolean;
   -- The subset of Upgrade_Server that is always safe to run
   -- automatically on every httpd startup (Drone/Swarm-style unattended
   -- redeploys, no operator ever runs `stabbypossum upgrade` by hand):
   -- master key bootstrap plus per-user signing-key keystore migration.
   -- Unlike Upgrade_Server, this never fails on an old/missing
   -- disk-layout version -- that broader, occasionally destructive
   -- migration stays an explicit admin action.

   --  Rewrites the stored hash for a password that has just been
   --  confirmed, so an account carrying the old SHA1 form moves to
   --  scrypt the first time its owner signs in.  The password itself
   --  does not change and the user is told nothing, because nothing
   --  happened that concerns them.
   function Upgrade_Password_Hash
     (Config   : Stabbypossum_Server_Config.Server_Config;
      UID      : String;
      Password : String) return Boolean;

   function Reset_Password
     (User     : Stabbypossum_Storage.User;
      Password : out Text) return Boolean;

   function Is_Muted (User : Stabbypossum_Storage.User; Actor : String)
      return Boolean;

   function Is_Manually_Muted
     (User : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   function Is_Automatically_Muted
     (User : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   --  A client app's mute: the row becomes Slow, unless it is None, which
   --  a mute never softens (doc/flags-five-levels.md).
   function Mute_Actor
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Origin : String := "client") return Boolean;

   function Unmute_Actor
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   --  All of these are rows of the reader's remote policy table: an
   --  account on None is blocked; on Fast, Chill or Slow it is what a
   --  client calls muted.
   function Is_Blocked
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   function Block_Actor
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Origin : String := "client") return Boolean;

   function Unblock_Actor
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   function Blocked_List
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value;

   --  "Do not put this in front of me": muted or blocked.  The two part
   --  company at the border -- a mute is taken in and dropped, a block
   --  is refused -- but neither is ever shown, so every filter that
   --  hides an actor's activity asks this rather than asking about the
   --  mute list alone.
   function Is_Silenced
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   function Muted_List
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value;

   function Automatically_Muted_List
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value;

   function Account_Block_Record
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Event  : Stabbypossum_Account_Block_Helpers.Account_Block_Event)
      return Integer;

   function Contact_List
     (User  : Stabbypossum_Storage.User;
      Cache : String) return Stabbypossum_JSON.Value;

   function Get_Following_Actor
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Object : out Stabbypossum_JSON.Value) return Boolean;

   function Is_Hidden (User : Stabbypossum_Storage.User; ID : String)
     return Boolean;

   function Hide_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Is_Draft_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Is_Scheduled_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Probe_Scheduled_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Stabbypossum_FS_Helpers.Path_Probe_Status;

   function Is_Follower (User : Stabbypossum_Storage.User; Actor : String)
      return Boolean;

   function Is_Following (User : Stabbypossum_Storage.User; Actor : String)
      return Boolean;

   function Add_Follower
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean;

   function Delete_Follower
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   function Add_Following
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Actor   : String;
      Message : Stabbypossum_JSON.Value) return Boolean;

   --  Rewrite the copy of a followed actor kept with the follow, from the
   --  actor as it is now.  The Groups page reads what a group allows from
   --  it, and it used to be written once, when the follow was sent.
   function Refresh_Following_Actor
     (User   : Stabbypossum_Storage.User;
      Actor  : String;
      Object : Stabbypossum_JSON.Value) return Boolean;

   function Get_Following
     (User    : Stabbypossum_Storage.User;
      Actor   : String;
      Message : out Stabbypossum_JSON.Value) return Boolean;

   function Delete_Following
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   --  The file a follow of Actor is kept in, written or not.
   function Following_Path
     (User  : Stabbypossum_Storage.User;
      Actor : String) return String;

   function Add_Pending_Follower
     (User    : Stabbypossum_Storage.User;
      Actor   : String;
      Message : Stabbypossum_JSON.Value) return Boolean;

   function Is_Pending_Follower
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   function Delete_Pending_Follower
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   function Add_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean;

   function Overwrite_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean;

   --  An actor shown before it was ever fetched: the author of a post that
   --  reached a timeline through somebody else, a follower whose actor
   --  never answered.  The page that shows it must open, so a placeholder
   --  -- its address, a type, a name read off the address -- is stored
   --  until the real actor replaces it.  It is never a key: a placeholder
   --  does not count as a cached actor where a signature is checked.
   Placeholder_Field : constant String := "instance_placeholder";

   function Is_Placeholder (Object : Stabbypossum_JSON.Value) return Boolean;

   --  Is the actor stored for Actor a placeholder?  False when there is
   --  none, or when it is the real one.
   function Is_Placeholder_Actor
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String) return Boolean;

   --  True when Actor is now in the object store, a placeholder written
   --  here or the actor already there.  Only https addresses.
   function Ensure_Placeholder_Actor
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String) return Boolean;

   --  Durable canonical replacement for protocol evidence that must survive
   --  restart before its source queue job may be acknowledged.
   function Overwrite_Object_Durable
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean;

   function Object_Exists
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean;

   subtype Object_Probe_Status is Stabbypossum_FS_Helpers.Path_Probe_Status;
   Object_Present : constant Object_Probe_Status :=
     Stabbypossum_FS_Helpers.Probe_Present;
   Object_Missing : constant Object_Probe_Status :=
     Stabbypossum_FS_Helpers.Probe_Missing;
   Object_Indeterminate : constant Object_Probe_Status :=
     Stabbypossum_FS_Helpers.Probe_Indeterminate;

   function Probe_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Object_Probe_Status;

   function Object_Age_Seconds
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Duration;

   function Object_Touch
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean;

   function Timeline_Touch
     (User : Stabbypossum_Storage.User) return Boolean;

   function Actor_Failure
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String;
      Op     : Natural) return Integer;

   function Get_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : out Stabbypossum_JSON.Value) return Boolean;

   function Get_Object_By_MD5
     (Config : Stabbypossum_Server_Config.Server_Config;
      MD5    : String;
      Object : out Stabbypossum_JSON.Value) return Boolean;

   function Get_Timeline_Object_By_MD5
     (User   : Stabbypossum_Storage.User;
      MD5    : String;
      Object : out Stabbypossum_JSON.Value) return Boolean;

   function Lists (User : Stabbypossum_Storage.User)
     return Stabbypossum_JSON.Value;

   function List_Find
     (User : Stabbypossum_Storage.User;
      Name : String) return String;

   function List_Create
     (User : Stabbypossum_Storage.User;
      Name : String) return String;

   function List_Remove
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function List_Members
     (User : Stabbypossum_Storage.User;
      ID   : String;
      Maximum_Bytes : Natural := 0) return Stabbypossum_JSON.Value;

   function List_Add_Member
     (User  : Stabbypossum_Storage.User;
      ID    : String;
      Actor : String) return Boolean;

   function List_Add_Member_MD5
     (User      : Stabbypossum_Storage.User;
      ID        : String;
      Actor_MD5 : String) return Boolean;

   function List_Delete_Member
     (User  : Stabbypossum_Storage.User;
      ID    : String;
      Actor : String) return Boolean;

   function List_Delete_Member_MD5
     (User      : Stabbypossum_Storage.User;
      ID        : String;
      Actor_MD5 : String) return Boolean;

   function Object_Children
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Stabbypossum_JSON.Value;

   function Object_Likes
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Stabbypossum_JSON.Value;

   function Object_Announces
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Maximum_Bytes : Natural := 0) return Stabbypossum_JSON.Value;

   function Object_Emoji_Reacts
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Stabbypossum_JSON.Value;

   --  A notification is keyed by the activity that caused it, so the
   --  status it embeds keeps a reference back to it: "<uid> <identity>"
   --  lines in the object's _n.idx, read when that status is deleted.
   function Add_Notification_Ref
     (Config   : Stabbypossum_Server_Config.Server_Config;
      ID       : String;
      UID      : String;
      Identity : String) return Boolean;

   function Object_Notification_Refs
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Stabbypossum_JSON.Value;

   function Delete_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean;

   --  A post the administrator erased from this server: erased/<md5>
   --  holds its id, and from then on no road writes it to object/ again
   --  (Store_Object answers as if it had).
   function Mark_Erased
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean;

   function Is_Erased
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean;

   --  The ids of the posts erased since Since, for the sweeps that clear
   --  what still names them.
   function Erased_Since
     (Config : Stabbypossum_Server_Config.Server_Config;
      Since  : Ada.Calendar.Time) return Stabbypossum_JSON.Value;

   --  The object's index files (likes, boosts, reactions, replies,
   --  parent, notifications), its .json left as it is.
   function Delete_Object_Indexes
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String) return Boolean;

   --  The user's own copies of a post: private, public, admire,
   --  bookmark, pinned, dislike.
   function Delete_User_Copies
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   --  Removes from ignored/ the activities that name Needle (any, when
   --  Needle is "") and are older than Older_Than; Removed counts them.
   --  False when the folder could not be read or a file not removed.
   function Clear_Ignored
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Needle     : String;
      Older_Than : Ada.Calendar.Time;
      Removed    : out Natural) return Boolean;

   function Add_Timeline_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Object : Stabbypossum_JSON.Value;
      Home_Index : Boolean := True;
      Federated_Index : Boolean := True) return Boolean;

   function Add_Federated_Timeline_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean;

   function Schedule_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean;

   function Store_Draft_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Object : Stabbypossum_JSON.Value) return Boolean;

   function Delete_Scheduled_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Delete_Draft_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Store_Static_File
     (User        : Stabbypossum_Storage.User;
      Source_Path : String;
      Name        : String) return Boolean;

   function Delete_Timeline_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Pin_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Unpin_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Bookmark_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   --  The local half of the hate button: remembers that this user voted,
   --  so the button stays lit across sessions.
   function Dislike_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean;

   function Undislike_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Unbookmark_Object
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Timeline_Object_Exists
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Timeline_Top_Level
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Max    : Natural := 256) return Stabbypossum_JSON.Value;

   --  The posts of the user's Home and of the federated timeline whose
   --  text holds every word of Query, or whose id or url is Query, as
   --  object MD5s, newest first: at most Show (0, no limit), after the
   --  first Skip.  Only the newest posts are read, as many as fit in a
   --  few seconds.
   function Content_Search
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Query  : String;
      Show   : Natural := 0;
      Skip   : Natural := 0) return Stabbypossum_JSON.Value;

   function Top_Ten
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Count  : Natural := 10) return Stabbypossum_JSON.Value;

   function Export_Posts
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Boolean;

   function Export_CSV
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return Boolean;

   function Admire_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Actor  : String;
      Like   : Boolean) return Boolean;

   function Timeline_Admire_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String;
      Actor  : String;
      Like   : Boolean) return Boolean;

   function Unadmire_Object
     (Config : Stabbypossum_Server_Config.Server_Config;
      ID     : String;
      Actor  : String;
      Like   : Boolean) return Boolean;

   function Delete_User_Admire
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Timeline_Emoji_React
     (Config   : Stabbypossum_Server_Config.Server_Config;
      User     : Stabbypossum_Storage.User;
      ID       : String;
      Reaction : Stabbypossum_JSON.Value) return Boolean;

   function Add_Emoji_React
     (Config   : Stabbypossum_Server_Config.Server_Config;
      ID       : String;
      Reaction : Stabbypossum_JSON.Value) return Boolean;

   function Delete_Emoji_React
     (Config      : Stabbypossum_Server_Config.Server_Config;
      ID          : String;
      Reaction_ID : String) return Boolean;

   function Archive_Ignored
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Message : Stabbypossum_JSON.Value) return Boolean;

   function Instance_Policy_Delivery_Record
     (Config     : Stabbypossum_Server_Config.Server_Config;
      URL        : String;
      Successful : Boolean) return Integer;

   function Instance_Apply_Probe_Report
     (Config      : Stabbypossum_Server_Config.Server_Config;
      Remote_Host : String;
      Software    : String;
      Report      : Stabbypossum_Instance_Policy_Helpers.Probe_Report)
      return Integer;

   function Instance_Handle_Signed_Activity
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Actor_URL : String) return Integer;

   --  Whether a stored object may still be in use by a local user, so the
   --  purge keeps it.  Anything that cannot be proven unused is kept.
   function Object_MD5_Referenced
     (Config : Stabbypossum_Server_Config.Server_Config;
      MD5    : String) return Boolean;

   --  Every object the timelines hold, from one listing of each timeline
   --  (the federated one, and Home, Notifications, Groups and Authored of
   --  every user), for one purge.  Complete is False when one of them
   --  could not be read whole, or a user not opened: then no object can
   --  be proven unused, as with Object_MD5_Referenced.
   type Object_References is record
      Keys     : Stabbypossum_Object_Keys.Key_Vectors.Vector;
      Complete : Boolean := True;
   end record;

   procedure Collect_Object_References
     (Config     : Stabbypossum_Server_Config.Server_Config;
      References : out Object_References);

   --  Object_MD5_Referenced, the timelines asked through References: the
   --  same answer, for data that did not change since they were collected.
   function Object_MD5_Referenced
     (Config     : Stabbypossum_Server_Config.Server_Config;
      References : Object_References;
      MD5        : String) return Boolean;

   function Instance_Block
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Instance : String) return Integer;

   function Instance_Unblock
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Instance : String) return Integer;

   function Instance_Hostname (URL : String) return String;

   function Is_Instance_Blocked
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String) return Boolean;

   --  See Stabbypossum_Instance_Auto_Block.Seconds_Since_Sweep.
   function Seconds_Since_Instance_Sweep
     (Base  : String;
      State : Stabbypossum_Instance_Auto_Block.Automatic_State)
      return Stabbypossum_Sweep_Schedule.Clock_Seconds;

   function Is_Instance_Manually_Blocked
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String) return Boolean;

   function Is_Instance_Automatically_Blocked
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String) return Boolean;

   --  Walks the hosts held in one of the automatic instance states, so
   --  a periodic sweep can ask the probes about them again.  Bounded:
   --  see Stabbypossum_Instance_Auto_Block.Map_Hosts_In_State.
   procedure Map_Instances_In_Automatic_State
     (Base    : String;
      State   : Stabbypossum_Instance_Auto_Block.Automatic_State;
      Limit   : Natural;
      Visited : out Natural;
      Visit   : not null access procedure (Host : String));

   function Is_Instance_Administratively_Passed
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String) return Boolean;

   function Enqueue_Output
     (Config   : Stabbypossum_Server_Config.Server_Config;
      User     : Stabbypossum_Storage.User;
      Message  : Stabbypossum_JSON.Value;
      Inbox    : String;
      Retries  : Natural := 0;
      P_Status : Integer := 0;
      No_Retry : Boolean := False;
      Target_Actor : String := "") return Boolean;

   function Enqueue_Webmention
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Message : Stabbypossum_JSON.Value) return Boolean;

   function Enqueue_Purge
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;

   function Enqueue_Fsck
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;

   function Enqueue_RSS_Hashtag_Poll
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;

   function Enqueue_Message
     (User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value;
      Retries : Natural := 0) return Boolean;

   function Enqueue_Actor_Refresh
     (User  : Stabbypossum_Storage.User;
      Actor : String;
      Forward_Seconds : Integer := 0) return Boolean;

   function Enqueue_Object_Request
     (User : Stabbypossum_Storage.User;
      ID   : String;
      Forward_Seconds : Integer := 0;
      Deliver_Home : Boolean := False) return Boolean;

   function Enqueue_Verify_Links
     (User : Stabbypossum_Storage.User) return Boolean;

   function User_Links
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value;

   function Write_User_Links
     (User  : Stabbypossum_Storage.User;
      Links : Stabbypossum_JSON.Value) return Boolean;

   function Enqueue_Collect_Outbox
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean;

   function Enqueue_Account_Import
     (User      : Stabbypossum_Storage.User;
      Operation : String;
      Account   : String;
      Batch     : String) return Boolean;

   function Enqueue_Collect_Replies
     (User : Stabbypossum_Storage.User;
      ID   : String) return Boolean;

   function Enqueue_Close_Question
     (User : Stabbypossum_Storage.User;
      ID   : String;
      Forward_Seconds : Integer := 0) return Boolean;

   function Purge_All
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;

   function Data_Fsck
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;
end Stabbypossum_Storage;
