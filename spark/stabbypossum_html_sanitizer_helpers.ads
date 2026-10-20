-- Allowlist-based HTML sanitizer for federated ActivityStreams `content`.
--
-- ActivityStreams `content` is conventionally already-formatted HTML
-- (paragraphs, line breaks, links, emphasis, lists) rather than plain text,
-- so it must not be blanket HTML-escaped the way plain fields such as
-- `summary`/`name` are -- that would show readers literal "<p>" tags
-- instead of rendering the paragraph. But it also arrives from an
-- unauthenticated remote actor with no sanitizer anywhere upstream of the
-- public post page (see stabbypossum_queue_inbound.adb / stabbypossum_storage.adb:
-- `content` is stored and later rendered verbatim), so it cannot be trusted
-- as-is either. This package keeps a small fixed allowlist of tags and
-- strips everything else, including every attribute except a
-- scheme-checked `href` on `<a>`.
--
-- Mirrors the client-side allowlist already used by the authenticated Web
-- UI (`allowedContentTags` / `safeURL` / `cleanHTML` in
-- static/stabbypossum/ui.js), so server-rendered and client-rendered
-- federated content agree on what is safe to keep.
package Stabbypossum_Html_Sanitizer_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Sanitize_Input_Length : constant Natural := 65_536;

   -- Allowed tags: p, br, a, span, del (the task's required minimum) plus
   -- the rest of the client-side allowlist (b, blockquote, code, em, i,
   -- li, ol, pre, s, strong, u, ul) so the server-rendered public post page
   -- and the authenticated client-rendered views treat the same federated
   -- markup the same way. Every attribute is stripped except `href` on
   -- `<a>`, which is kept only when Stabbypossum_String_Helpers.
   -- Is_Safe_Href_Scheme accepts its scheme (http, https, or no scheme at
   -- all); anything else (javascript:, data:, vbscript:, protocol-relative
   -- "//...", ...) drops the href and keeps a bare "<a>". Any tag not on
   -- the allowlist is removed but its inner text is preserved, so ordinary
   -- text around a stripped tag (e.g. an <img onerror=...> attachment
   -- markup smuggled into content) still reads naturally without the
   -- dangerous markup surviving.
   function Sanitize_Content (Value : String) return String
     with
       Global => null,
       Pre  =>
         Value'Length <= Max_Sanitize_Input_Length
         and then Value'Last <= Natural'Last - 4096,
       Post =>
         Sanitize_Content'Result'Length <= Value'Length * 20 + 256;

end Stabbypossum_Html_Sanitizer_Helpers;
