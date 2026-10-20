with Stabbypossum_String_Helpers;

package Stabbypossum_Emoji_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Shortcode_Length : constant Natural := 128;
   Min_Picker_Query_Length : constant Natural := 3;

   function Shortcode_Accepted (Value : String) return Boolean
     with
       Global => null,
       Post =>
         (if Shortcode_Accepted'Result then
            Value'Length in 3 .. Max_Shortcode_Length + 2
            and then Value (Value'First) = ':'
            and then Value (Value'Last) = ':');

   --  A bundled shortcode has a stable collection namespace followed by
   --  the semantic name used by picker searches: :collection_name:.
   --  Further underscores are part of the semantic name.
   function Bundled_Shortcode_Accepted (Value : String) return Boolean
     with
       Global => null,
       Post =>
         (if Bundled_Shortcode_Accepted'Result then
            Shortcode_Accepted (Value));

   --  Picker queries are sent without surrounding colons.  Keep this
   --  predicate independent of HTTP/JSON so every adapter shares one
   --  bounded ASCII input contract.
   function Picker_Query_Accepted (Query : String) return Boolean
     with
       Global => null,
       Post =>
         (if Picker_Query_Accepted'Result then
            Query'Length in
              Min_Picker_Query_Length .. Max_Shortcode_Length);

   --  Match from the start of the semantic name.  For :collection_name:
   --  that means the portion after the first underscore; unnamespaced
   --  federated shortcodes are matched from the start of their full name.
   function Picker_Query_Matches_Shortcode
     (Query     : String;
      Shortcode : String) return Boolean
     with
       Global => null,
       Post =>
         (if Picker_Query_Matches_Shortcode'Result then
            Picker_Query_Accepted (Query)
            and then Shortcode_Accepted (Shortcode));

   -- Runtime configuration and bundled entries may replace an existing
   -- shortcode; federated cache entries may only fill a missing one.  The
   -- adapter passes the source policy as May_Overwrite and delegates the
   -- actual decision here.
   function Catalog_Entry_Should_Be_Stored
     (Already_Present : Boolean;
      May_Overwrite   : Boolean) return Boolean
     with
       Global => null,
       Post =>
         Catalog_Entry_Should_Be_Stored'Result =
           (May_Overwrite or else not Already_Present);

   -- The picker exposes only URL-backed image entries.  An unknown file
   -- extension is accepted because valid emoji upload/static routes need
   -- not encode their MIME type in the URL; known non-image media are
   -- rejected.
   function Picker_URL_Accepted
     (URL        : String;
      Media_Type : String) return Boolean
     with
       Global => null,
       Post =>
         Picker_URL_Accepted'Result =
           (Stabbypossum_String_Helpers.Is_HTTP_URL (URL)
            and then
              (Stabbypossum_String_Helpers.Starts_With (Media_Type, "image/")
               or else Media_Type = "application/octet-stream"));

end Stabbypossum_Emoji_Helpers;
