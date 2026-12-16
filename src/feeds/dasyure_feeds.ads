with Dasyure_JSON;

with Dasyure_Server_Config;
with Dasyure_Storage;

--  RSS and Atom feeds as local accounts (doc/feed-actors.md).  A feed is
--  an account of kind feed, one per feed, added by the administrator;
--  each new entry is a post of that account, and everybody follows it or
--  not like any other account.
package Dasyure_Feeds is

   --  The posts a feed account keeps; a newer one removes the oldest.
   Max_Posts : constant := 40;

   --  The Feeds page: how often every feed is read, and how many new
   --  entries one reading may post at most, per feed.
   Min_Poll_Minutes : constant := 15;
   Max_Poll_Minutes : constant := 24 * 60;
   Min_New_Entries  : constant := 1;
   Max_New_Entries  : constant := 20;

   type Settings is record
      Poll_Minutes : Positive := 240;
      New_Entries  : Positive := 5;
   end record;

   function Current_Settings
     (Config : Dasyure_Server_Config.Server_Config) return Settings;

   --  False when a number is out of range or the file was not written.
   function Save_Settings
     (Config : Dasyure_Server_Config.Server_Config;
      Value  : Settings) return Boolean;

   --  The administrator adds a feed: URL is the feed, or a page that
   --  names one in a <link rel="alternate">.  The account is made, with
   --  the feed's title, description, site and image; the entries already
   --  in the feed are taken as read.  UID is the new account; Error a
   --  sentence for the page when it is not made ("" when it is).
   procedure Add
     (Config : Dasyure_Server_Config.Server_Config;
      URL    : String;
      NSFW   : Boolean;
      UID    : out Dasyure_Storage.Text;
      Error  : out Dasyure_Storage.Text);

   function Set_NSFW
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      NSFW   : Boolean) return Boolean;

   --  For the Feeds page: url, nsfw, posts, failing_since (unix seconds,
   --  0 when it is not failing), last_read (unix seconds, 0 never).
   function Info (User : Dasyure_Storage.User) return Dasyure_JSON.Value;

   --  The feed account goes, whoever follows it.  At once its posts
   --  are deleted, the Delete sent, and it is shown nowhere; a reading
   --  that finds the posts gone lets its followers go -- the remote ones
   --  told with a Reject, the local ones forgotten on both sides -- and
   --  the next reading removes the account like any other.  It stays
   --  until then because what it sends is signed with its key.
   function Leaving (User : Dasyure_Storage.User) return Boolean;

   function Remove
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Boolean;

   --  Every feed account read once; before it, the feeds the users had
   --  in their own feeds.json become feed accounts they follow.
   procedure Poll_All (Config : Dasyure_Server_Config.Server_Config);

end Dasyure_Feeds;
