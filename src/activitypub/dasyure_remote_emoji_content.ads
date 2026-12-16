with Dasyure_JSON;
with Dasyure_Server_Config;

package Dasyure_Remote_Emoji_Content is

   -- Returns the persisted remote-emoji registry as a JSON object.  Callers
   -- that present a unified emoji catalog use this boundary instead of
   -- reading remote-emojis.json themselves.
   function Remote_Emoji_Map
     (Config : Dasyure_Server_Config.Server_Config)
      return Dasyure_JSON.Value;

   -- All persistence/fetch logic for remote (federated) custom emoji:
   -- caching a fetched image locally under basedir/emoji, remembering it
   -- in the remote-emojis.json registry, and rewriting an inbound
   -- object's Emoji tags to point at the local cached copy. Every network
   -- fetch goes through Dasyure_Remote_Emoji_Helpers' proved
   -- size/content-type/SSRF-safety checks first (Cache_Remote_Emoji);
   -- Import_Remote_Emoji_Tags additionally caps how many distinct Emoji
   -- tags a single inbound object can trigger fetches for
   -- (Max_Remote_Emoji_Tags_Per_Object), so one crafted object can't fan
   -- out into an unbounded burst of outbound requests.

   function Remote_Emoji_Registry_Path
     (Config : Dasyure_Server_Config.Server_Config) return String;

   function Remote_Emoji_Cache_Dir
     (Config : Dasyure_Server_Config.Server_Config) return String;

   function Remote_Emoji_Public_URL
     (Config : Dasyure_Server_Config.Server_Config;
      Name   : String) return String;

   -- Fetches Remote_URL, validates it against Dasyure_Remote_Emoji_
   -- Helpers' policy, caches it under basedir/emoji, and records it in
   -- the registry. Returns the new local URL, or "" if the fetch/policy
   -- check/cache write failed for any reason (never raises).
   function Cache_Remote_Emoji
     (Config     : Dasyure_Server_Config.Server_Config;
      Tag_Name   : String;
      Remote_URL : String) return String;

   -- Returns a copy of Object with every non-local Emoji tag's icon.url
   -- rewritten to point at a locally-cached copy (fetching/caching it
   -- first if not already cached). Tags beyond Max_Remote_Emoji_Tags_Per_
   -- Object are left as found (icon.url unchanged, still whatever the
   -- remote sender declared) rather than triggering another fetch.
   function Import_Remote_Emoji_Tags
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value) return Dasyure_JSON.Value;

end Dasyure_Remote_Emoji_Content;
