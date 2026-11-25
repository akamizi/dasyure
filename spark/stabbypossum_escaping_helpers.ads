package Stabbypossum_Escaping_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Escape_Input_Length : constant Natural := 65_536;

   function HTML_Encode (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length,
       Post => HTML_Encode'Result'Length <= Value'Length * 6;

   function OAuth_HTML_String (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length,
       Post => OAuth_HTML_String'Result'Length <= Value'Length * 6;

   function UI_HTML_String (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length,
       Post => UI_HTML_String'Result'Length <= Value'Length * 6;

   function URL_Query_Encode (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length,
       Post => URL_Query_Encode'Result'Length <= Value'Length * 3;

   -- Escapes '#'/'@' (so linked text isn't re-picked-up as a hashtag/
   -- mention by a later formatting pass) and also '"'/'<'/'>' so the
   -- result is safe to place both as HTML element content and inside a
   -- double-quoted HTML attribute value -- this is the only escaping
   -- Format_URL/Format_Markdown_Link/Format_Markdown_Image apply before
   -- building an <a href="..."> from federated or locally-authored text.
   function Protect_Tag_Chars (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length,
       Post => Protect_Tag_Chars'Result'Length <= Value'Length * 5;

   function Strip_URL_Trailing (Value : String) return String
     with
       Global => null,
       Post => Strip_URL_Trailing'Result'Length <= Value'Length;

   function Format_Markdown_Link (Value : String) return String
     with
       Global => null,
       Pre => Value'Length <= Max_Escape_Input_Length;

   function Format_URL (Value : String) return String
     with
       Global => null,
       Pre => Value'Length <= Max_Escape_Input_Length;

   function Strip_HTML (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length,
       Post => Strip_HTML'Result'Length <= Value'Length;

   --  Text taken out of HTML, as a feed's entries are: its character
   --  references (&#34; &#x27;) and the five named ones of XML plus
   --  &nbsp; become the characters they stand for, in UTF-8.  Anything
   --  else after an '&' is kept as it is.  The result is plain text, to
   --  be escaped again wherever it is put into HTML.
   function Decode_HTML_Entities (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length,
       Post => Decode_HTML_Entities'Result'Length <= Value'Length;

   -- For a local custom-emoji's plain-text replacement value (an
   -- emojis.json entry that isn't an image URL, e.g. ":thinking:" ->
   -- "&#127866;" or a literal Unicode emoji character): escapes only
   -- '<'/'>'/'"', deliberately NOT '&', because a legitimate replacement
   -- is itself often a raw numeric/named HTML entity that the later
   -- content-formatting pass (Note_Content_With_Tags) must still
   -- recognize and pass through unescaped. Without this, an
   -- admin-authored (or accidentally merged) emojis.json entry containing
   -- '<'/'>' would inject unescaped markup into every post/profile field
   -- that happens to use that shortcode -- the one step in the content
   -- pipeline that substitutes config-sourced text after the original
   -- content has already been escaped by Plain_Text_Content/Markdown_Content.
   function Escape_Emoji_Replacement_Text (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length,
       Post => Escape_Emoji_Replacement_Text'Result'Length <= Value'Length * 6;

end Stabbypossum_Escaping_Helpers;
