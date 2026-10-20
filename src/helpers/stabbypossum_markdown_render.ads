--  Turning a post's Markdown into HTML, with GitHub's own renderer.
--
--  What this replaces knew six things -- a rule, three heading levels,
--  a quote, a list and a fence -- and put everything else on the page
--  as the author had typed it.  A table came out as rows of pipes.
--  Markdown is a larger language than it looks, and the way to get all
--  of it right is not to write it a second time: this is cmark-gfm,
--  through the bridge in cmark_bridge.c, with tables, task lists,
--  strikethrough and autolinks turned on.
--
--  Where it is used matters.  This renders a payload on its way into a
--  local reader's timeline, and only when that payload says it is
--  Markdown; what goes out to other instances is untouched, because
--  their allowlists do not carry tables and there is nothing to gain by
--  sending markup they will strip.  The delivered copy is marked
--  text/html afterwards, so a delivery run twice does not render its
--  own output.
--
--  The result still passes the sanitizer before it is shown.  The
--  bridge keeps the author's own HTML rather than swallowing it, and
--  neuters the tags that turn a document into a program.
package Stabbypossum_Markdown_Render is

   --  The five characters that would otherwise close a tag or an
   --  attribute.
   function HTML_Escape (Value : String) return String;

   --  A whole body: headings, emphasis, lists, quotes, code fences,
   --  tables, task lists, strikethrough and autolinks.  A renderer
   --  failure returns the source as preformatted text rather than
   --  nothing, because the source is worth more than an empty post.
   function To_HTML (Markdown : String) return String;

end Stabbypossum_Markdown_Render;
