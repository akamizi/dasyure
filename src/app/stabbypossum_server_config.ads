with Ada.Strings.Unbounded;
with Stabbypossum_JSON;

package Stabbypossum_Server_Config is
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type Server_Config is record
      Basedir  : Text;
      Host     : Text;
      Prefix   : Text;
      Address  : Text;
      Port     : Natural := 0;
      Protocol : Text;
      Baseurl  : Text;
      Title    : Text;
      Short_Description : Text;
      Favicon_URL : Text;
      Admin_Email : Text;
      Admin_Account : Text;
      VKey : Text;
      Debug    : Boolean := False;
      Queue_Retry_Minutes : Natural := 0;
      Queue_Retry_Max : Natural := 0;
      Queue_Timeout   : Natural := 0;
      Queue_Timeout_2 : Natural := 0;
      Dead_Instance_Days : Natural := 0;
      RSS_Hashtag_Poll_Hours : Natural := 0;
      Max_Public_Entries : Natural := 0;
      Max_Poll_Options : Natural := 0;
      Max_Poll_Option_Length : Natural := 0;
      Timeline_Purge_Days : Natural := 0;
      Local_Purge_Days : Natural := 0;
      --  Days a terminal spool job (quarantine/failed/exhausted) is kept
      --  before the nightly purge removes it; 0 keeps them forever.
      Spool_Terminal_Retention_Days : Natural := 7;
      --  At most this many terminal jobs per spool partition; the oldest
      --  past it go at the hourly purge.  0 means no count limit.
      Spool_Terminal_Max_Items : Natural := 1024;
      --  A C2S request without an Idempotency-Key is given one derived
      --  from the account and the request, kept an hour after it ends:
      --  the same text posted twice by one account within that hour is
      --  one post (doc/spool-memory.md; the owner's open decision).
      C2S_Derived_Idempotency : Boolean := True;
      Min_Account_Age : Natural := 0;
      Propagate_Local_Purge : Boolean := False;
      Keep_Replied_Posts : Boolean := False;
      Keep_Replied_Me : Boolean := False;
      Shared_Inboxes : Boolean := False;
      Purge_Static : Boolean := False;
      Disable_EmojiReact : Boolean := False;
      Disable_Block_Notifications : Boolean := False;
      HTTP_Headers  : Stabbypossum_JSON.Value;
   end record;

   --  The part of the instance's face an administrator may change while
   --  it runs.  server.json is the deployment's business and needs a
   --  restart; this is read on every use.
   type Public_Profile is record
      About       : Text;
      Admin_Email : Text;
   end record;

   function Load (Basedir : String) return Server_Config;

   --  Where server.json and the writable public-profile overlay are.
   function Active_Config_Path (Basedir : String) return String;
   function Public_Profile_Path (Basedir : String) return String;

   --  Re-read the writable public-profile overlay so an administrative
   --  change becomes visible without restarting the server.  server.json
   --  remains the read-only deployment default.
   function Load_Public_Profile (Config : Server_Config) return Public_Profile;

   --  The overlay holds these two fields only; a save writes both.
   function Save_Public_Profile
     (Config      : Server_Config;
      About       : String;
      Admin_Email : String) return Boolean;

   --  Authorized fetch (Mastodon's Secure Mode): a GET for this server's
   --  ActivityPub documents has to be signed.  On while the file
   --  authorized-fetch is in the base directory, which only the
   --  administrator's page writes; every request asks, so a change
   --  holds from the next one.
   function Authorized_Fetch (Config : Server_Config) return Boolean;

   function Save_Authorized_Fetch
     (Config : Server_Config;
      On     : Boolean) return Boolean;
end Stabbypossum_Server_Config;
