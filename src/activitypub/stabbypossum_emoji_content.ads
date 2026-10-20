with Stabbypossum_JSON;
with Stabbypossum_Server_Config;

package Stabbypossum_Emoji_Content is

   -- Starts a process-lifetime background task that discovers and parses
   -- every bundled emoji-packs/*/emojis.snippet.json. The completed catalog
   -- is published atomically; requests made while it is loading see no
   -- partial bundled catalog.
   procedure Start_Bundled_Emoji_Catalog_Load;

   -- Synchronous/idempotent form used as a fallback by single-shot CLI
   -- commands. If the background task is already loading, this returns
   -- immediately.
   procedure Initialize_Bundled_Emoji_Catalog;

   -- Returns the one canonical shortcode -> absolute URL/text map used by
   -- the picker, outgoing content and emoji reactions.  Runtime emojis.json
   -- entries override all automatically discovered bundled packs; cached
   -- federated emoji fill
   -- only names that are not already local.
   function Emoji_Map
     (Config : Stabbypossum_Server_Config.Server_Config)
      return Stabbypossum_JSON.Value;

   function Emoji_Map_Value
     (Config : Stabbypossum_Server_Config.Server_Config;
      Name   : String) return String;

   function Resolve_Emoji_URL
     (Config : Stabbypossum_Server_Config.Server_Config;
      Value  : String) return String;

   -- Adds an ActivityStreams "Emoji" tag object (id/type/name/updated/icon)
   -- describing a custom emoji to Tags. The array is replaced through the
   -- JSON helper; other copies are unchanged. Reinsert it explicitly if it
   -- was extracted from a parent object.
   procedure Add_Emoji_Tag
     (Tags : in out Stabbypossum_JSON.Value;
      Name : String;
      URL  : String);

   -- Scans Value for every ":shortcode:" defined in the instance's
   -- emojis.json. A shortcode mapped to an image URL gets an Emoji tag
   -- appended to Tags (Value itself is left untouched, matching the
   -- Mastodon/ActivityPub convention: the text keeps the literal
   -- shortcode, clients substitute it using the emojis/tag metadata). A
   -- shortcode mapped to a plain-text replacement (legacy emoticon-style
   -- entries) is substituted directly into the returned text instead.
   -- Shared by outbound post content and a local actor's own display
   -- name, so the two behave identically.
   function Apply_Emojis
     (Config : Stabbypossum_Server_Config.Server_Config;
      Value  : String;
      Tags   : in out Stabbypossum_JSON.Value) return String;

end Stabbypossum_Emoji_Content;
