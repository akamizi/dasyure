package Dasyure_String_Helpers
  with SPARK_Mode
is
   pragma Pure;
   function Trim_OWS (Value : String) return String
     with Global => null,
       Post => Trim_OWS'Result'First = 1 and then Trim_OWS'Result'Length <= Value'Length;

   function Starts_With (Value, Prefix : String) return Boolean
     with
       Global => null,
       Post =>
         Starts_With'Result =
           (Prefix'Length <= Value'Length
            and then
              (for all Index in Prefix'Range =>
                 Value (Value'First + (Index - Prefix'First))
                 = Prefix (Index)));

   function Ends_With (Value, Suffix : String) return Boolean
     with
       Global => null,
       Post =>
         Ends_With'Result =
           (Suffix'Length <= Value'Length
            and then
              (for all Index in Suffix'Range =>
                 Value (Value'Last - (Suffix'Last - Index))
                 = Suffix (Index)));

   function Ends_With_ASCII_Case_Insensitive
     (Value, Suffix : String) return Boolean
     with Global => null;

   function Contains_ASCII_Case_Insensitive
     (Value, Token : String) return Boolean
     with Global => null;

   function Is_HTTP_URL (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Is_HTTP_URL'Result =
           (Starts_With (Value, "https://")
            or else Starts_With (Value, "http://"));

   -- True for an absolute http(s) URL, or for a value with no scheme-like
   -- prefix at all (a same-document-relative reference, e.g. "/foo" or
   -- "bar/baz"). False for any other scheme ("javascript:", "data:",
   -- "vbscript:", "mailto:", ...) and for a protocol-relative "//host/path"
   -- reference, which is rejected out of caution even though it cannot by
   -- itself execute script: a browser resolves "//host" against whatever
   -- scheme served the current page, and the only paths that call this
   -- reject the ambiguity instead of relying on that being http(s).
   -- Shared by the public Blog attachment-href check and the federated
   -- content-sanitizer's <a href> check so both use one scheme predicate.
   function Is_Safe_Href_Scheme (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Safe_Href_Scheme'Result =
           (Is_HTTP_URL (Value)
            or else
              (not (Value'Length >= 2
                    and then Value (Value'First) = '/'
                    and then Value (Value'First + 1) = '/')
               and then
                 (for all Index in Value'Range =>
                    (if Value (Index) = ':' then
                       (for some Slash in Value'First .. Index - 1 =>
                          Value (Slash) = '/')))));

   function Is_Present (Value : String) return Boolean
     with
       Global => null,
       Post => Is_Present'Result = (Value'Length > 0);

   function Is_Hex_Character (Ch : Character) return Boolean
     with
       Global => null,
       Post =>
         Is_Hex_Character'Result =
           (Ch in '0' .. '9'
            or else Ch in 'a' .. 'f'
            or else Ch in 'A' .. 'F');

   function Hex_Value (Ch : Character) return Integer
     with
       Global => null,
       Post =>
         Hex_Value'Result in -1 .. 15
         and then
           (if Is_Hex_Character (Ch) then Hex_Value'Result >= 0
            else Hex_Value'Result = -1);

   function Is_Hex_String (Value : String) return Boolean
     with
       Global => null,
       Post =>
         (if Value'Length = 0 then not Is_Hex_String'Result)
         and then
           (if Is_Hex_String'Result then
              (for all Index in Value'Range =>
                 Is_Hex_Character (Value (Index))));

   function Is_Hex_MD5 (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Hex_MD5'Result = (Value'Length = 32 and then Is_Hex_String (Value));

   function Is_Hashtag_Character (Ch : Character) return Boolean
     with
       Global => null,
       Post =>
         Is_Hashtag_Character'Result =
           (Ch in 'A' .. 'Z'
            or else Ch in 'a' .. 'z'
            or else Ch in '0' .. '9'
            or else Ch = '_');

   function Is_Mention_Host_Character (Ch : Character) return Boolean
     with
       Global => null,
       Post =>
         Is_Mention_Host_Character'Result =
           (Ch in 'A' .. 'Z'
            or else Ch in 'a' .. 'z'
            or else Ch in '0' .. '9'
            or else Ch = '.'
            or else Ch = '-');

   --  The last character of the user name that starts at First, after its
   --  "@".  Dots and dashes belong to it only inside a full address, as in
   --  "@first.last@host": elsewhere they are the writer's punctuation.
   function Mention_User_Last (Value : String; First : Positive) return Positive
     with
       Global => null,
       Pre =>
         First in Value'Range
         and then Value'Last < Integer'Last
         and then Is_Hashtag_Character (Value (First)),
       Post =>
         Mention_User_Last'Result in First .. Value'Last
         and then Is_Hashtag_Character (Value (Mention_User_Last'Result))
         and then
           (for all Index in First .. Mention_User_Last'Result =>
              Is_Hashtag_Character (Value (Index))
              or else Value (Index) in '.' | '-');

   function Has_Non_ASCII (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Has_Non_ASCII'Result =
           (for some Index in Value'Range =>
              Character'Pos (Value (Index)) > 127);

   function Strip_Leading_Hashes (Value : String) return String
     with
       Global => null,
       Post =>
         Strip_Leading_Hashes'Result'Length <= Value'Length
         and then
           (if Strip_Leading_Hashes'Result'Length > 0 then
              Strip_Leading_Hashes'Result
                (Strip_Leading_Hashes'Result'First) /= '#')
         and then
           (if Value'Length > 0 then
              Strip_Leading_Hashes'Result'Last <= Value'Last);

   -- Strips exactly one leading '#', not a run of them -- deliberately
   -- distinct from Strip_Leading_Hashes above, which strips a whole run.
   -- "##tag" gives "#tag" here, "tag" there. Do not merge these: callers
   -- rely on the specific one they picked.
   function Strip_Single_Leading_Hash (Value : String) return String
     with
       Global => null,
       Pre  => Value'Length = 0 or else Value'First < Positive'Last,
       Post =>
         Strip_Single_Leading_Hash'Result'Length <= Value'Length
         and then
           (if Value'Length > 0 and then Value (Value'First) = '#' then
              Strip_Single_Leading_Hash'Result'Length = Value'Length - 1
            else
              Strip_Single_Leading_Hash'Result'Length = Value'Length);

   -- Canonical display/comparison form: any run of leading '#' collapses to
   -- exactly one. "##tag", "#tag", and "tag" all normalize to "#tag"; ""
   -- normalizes to "". Not used by the MD5-based tag index lookup (which
   -- wants the bare tag with no '#' at all, see Strip_Single_Leading_Hash) --
   -- for canonicalizing a tag for display or for comparing two tag inputs.
   function Normalize_Tag (Value : String) return String
     with
       Global => null,
       Pre  => Value'First = 1 and then Value'Length <= 65_536,
       Post =>
         (if Strip_Leading_Hashes (Value)'Length = 0 then
            Normalize_Tag'Result'Length = 0
          else
            Normalize_Tag'Result'Length
              = Strip_Leading_Hashes (Value)'Length + 1
            and then Normalize_Tag'Result (Normalize_Tag'Result'First) = '#');

   function Strip_Leading_Tag_Marks (Value : String) return String
     with
       Global => null,
       Post =>
         Strip_Leading_Tag_Marks'Result'Length <= Value'Length
         and then
           (if Strip_Leading_Tag_Marks'Result'Length > 0 then
              Strip_Leading_Tag_Marks'Result
                (Strip_Leading_Tag_Marks'Result'First) /= '#'
              and then Strip_Leading_Tag_Marks'Result
                (Strip_Leading_Tag_Marks'Result'First) /= '@');

   function Strip_Surrounding_At_Signs (Value : String) return String
     with
       Global => null,
       Post =>
         Strip_Surrounding_At_Signs'Result'Length <= Value'Length
         and then
           (if Strip_Surrounding_At_Signs'Result'Length > 0 then
              Strip_Surrounding_At_Signs'Result
                (Strip_Surrounding_At_Signs'Result'First) /= '@'
              and then Strip_Surrounding_At_Signs'Result
                (Strip_Surrounding_At_Signs'Result'Last) /= '@');

   function Strip_Surrounding_Colons (Value : String) return String
     with
       Global => null,
       Post =>
         Strip_Surrounding_Colons'Result'Length <= Value'Length
         and then
           (if Strip_Surrounding_Colons'Result'Length > 0 then
              Strip_Surrounding_Colons'Result
                (Strip_Surrounding_Colons'Result'First) /= ':'
              and then Strip_Surrounding_Colons'Result
                (Strip_Surrounding_Colons'Result'Last) /= ':');

   function Strip_Query (Value : String) return String
     with
       Global => null,
       Post =>
         Strip_Query'Result'Length <= Value'Length
         and then
           (for all Index in Strip_Query'Result'Range =>
              Strip_Query'Result (Index)
              = Value (Value'First + (Index - Strip_Query'Result'First)))
         and then
           (for all Index in Strip_Query'Result'Range =>
              Strip_Query'Result (Index) /= '?');

   -- Canonical extension -> media-type table for attachments/media (images,
   -- video, audio, plain text). This is the single source of truth other
   -- classifiers delegate to (Dasyure_Content_Type_Helpers.
   -- Attachment_Media_Type, the Mastodon-API media upload/emoji-filter call
   -- sites in dasyure_mastoapi.adb) instead of keeping their own
   -- hand-written extension chains that can silently drift out of sync with
   -- each other -- see the 2026-08 JOURNAL.md entry on the missing ".webm"
   -- case for what that drift costs in practice. Values cross-checked
   -- against nginx's conf/mime.types. Unknown extensions fall back to
   -- "application/octet-stream", never an empty string or an exception.
   function Media_Type_By_Ext (Value : String) return String
     with Global => null;

   --  The longest post this server takes, in characters, counting the
   --  content warning with the text.
   Max_Status_Characters : constant := 50_000;

   --  Title and Text are UTF-8: a character is a byte that does not
   --  continue another.
   function Within_Status_Limit (Title, Text : String) return Boolean
     with Global => null;
end Dasyure_String_Helpers;
