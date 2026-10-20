package Stabbypossum_Content_Type_Helpers
  with SPARK_Mode
is
   pragma Pure;

   -- UI_Static_Content_Type stays a separate classifier on purpose: it
   -- serves a different domain (the Web UI's own static assets -- CSS/JS/
   -- fonts) with different matching rules (case-sensitive substring, not
   -- suffix) and a different, unrelated extension set. See TODO.md Phase 4.
   --
   -- Attachment_Media_Type is NOT a second independent table: it delegates
   -- to Stabbypossum_String_Helpers.Media_Type_By_Ext, which is the single
   -- canonical extension -> media-type source of truth for attachments/
   -- media across the codebase. Add new extensions there, not here.

   function Extension_From_Last_Dot (Name : String) return String
     with
       Global => null,
       Post =>
         Extension_From_Last_Dot'Result'Length <= Name'Length
         and then
           (if (for all Ch of Name => Ch /= '/') then
              (for all Ch of Extension_From_Last_Dot'Result => Ch /= '/'));

   -- Untrusted-filename-safe variant: isolates the last "/"-separated
   -- component first (same idea as Ada.Directories.Simple_Name, but pure),
   -- then finds the extension within it. Ada.Directories.Compose rejects any
   -- Name containing a directory separator (raises Name_Error), so an
   -- unsanitized client-supplied filename such as "a.b/c" must never be
   -- allowed to leak a "/" into a returned extension.
   function Safe_Extension_From_Filename (Filename : String) return String
     with
       Global => null,
       Pre  => Filename'First = 1 and then Filename'Length <= 8_192,
       Post =>
         Safe_Extension_From_Filename'Result'Length <= Filename'Length
         and then
           (for all Ch of Safe_Extension_From_Filename'Result => Ch /= '/');

   function Attachment_Media_Type (URL : String) return String
     with Global => null;

   -- ActivityStreams2 Object type for an attachment, derived from its
   -- already-classified media type (e.g. Attachment_Media_Type's result),
   -- not from the extension directly: "Image"/"Video"/"Audio" for a
   -- recognized prefix, "Document" otherwise (the AS2-generic fallback).
   function AS2_Type_For_Media_Type (Mime : String) return String
     with Global => null;

   function UI_Static_Content_Type (Path : String) return String
     with Global => null;

end Stabbypossum_Content_Type_Helpers;
