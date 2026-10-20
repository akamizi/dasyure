with Stabbypossum_HTTP_Out_Helpers;

package Stabbypossum_Remote_Emoji_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Remote_Emoji_Shortcode_Length    : constant Natural := 64;
   Max_Remote_Emoji_URL_Length          : constant Natural := 2_048;
   Max_Remote_Emoji_Content_Type_Length : constant Natural := 128;
   Max_Remote_Emoji_Bytes               : constant Natural := 1_048_576;

   -- Caps how many distinct Emoji tags a single inbound object (a Note,
   -- an actor, a Like/EmojiReact) can trigger a remote fetch for. Without
   -- this, one crafted object with hundreds of fake Emoji tags -- each a
   -- different URL -- would fire hundreds of outbound fetches from a
   -- single message; the per-file size/content-type/SSRF checks above
   -- bound each individual fetch but not how many a single object can
   -- start at once.
   Max_Remote_Emoji_Tags_Per_Object : constant Natural := 30;

   type Remote_Emoji_Check_Status is
     (Remote_Emoji_OK,
      Remote_Emoji_Bad_Name,
      Remote_Emoji_Bad_URL,
      Remote_Emoji_Bad_Content_Type,
      Remote_Emoji_Too_Large,
      Remote_Emoji_Empty_Body);

   type Remote_Emoji_Check_Result is record
      Status : Remote_Emoji_Check_Status := Remote_Emoji_Bad_Name;
   end record;

   function Remote_Emoji_Accepted
     (Result : Remote_Emoji_Check_Result) return Boolean
   with
     Global => null,
     Post =>
       Remote_Emoji_Accepted'Result =
         (Result.Status = Remote_Emoji_OK);

   function Is_Remote_Emoji_Shortcode_Character
     (Ch : Character) return Boolean
   with
     Global => null,
     Post =>
       Is_Remote_Emoji_Shortcode_Character'Result =
         (Ch in 'A' .. 'Z'
          or else Ch in 'a' .. 'z'
          or else Ch in '0' .. '9'
          or else Ch = '_');

   function Is_Remote_Emoji_Shortcode
     (Value : String) return Boolean
   with
     Global => null,
     Post =>
       (if Is_Remote_Emoji_Shortcode'Result then
          Value'Length in 1 .. Max_Remote_Emoji_Shortcode_Length
          and then
            (for all Index in Value'Range =>
               Is_Remote_Emoji_Shortcode_Character (Value (Index))));

   function Is_Remote_Emoji_Tag_Name
     (Value : String) return Boolean
   with
     Global => null,
     Post =>
       (if Is_Remote_Emoji_Tag_Name'Result then
          Value'Length in 3 .. Max_Remote_Emoji_Shortcode_Length + 2
          and then Value (Value'First) = ':'
          and then Value (Value'Last) = ':');

   function Is_Remote_Emoji_URL_Safe
     (URL : String) return Boolean
   with
     Global => null,
     Post =>
       (if Is_Remote_Emoji_URL_Safe'Result then
          URL'Length in 8 .. Max_Remote_Emoji_URL_Length
          and then Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (URL));

   function Is_Remote_Emoji_Content_Type
     (Content_Type : String) return Boolean
   with
     Global => null,
     Post =>
       (if Is_Remote_Emoji_Content_Type'Result then
          Content_Type'Length <= Max_Remote_Emoji_Content_Type_Length);

   function Is_Remote_Emoji_URL_Extension
     (URL : String) return Boolean
   with Global => null;

   function Remote_Emoji_Cache_Extension
     (Content_Type : String) return String
   with
     Global => null,
     Pre => Is_Remote_Emoji_Content_Type (Content_Type);

   function Is_Remote_Emoji_Cache_Name
     (Name : String) return Boolean
   with
     Global => null;

   function Check_Remote_Emoji
     (Name         : String;
      URL          : String;
      Content_Type : String;
      Body_Length  : Natural) return Remote_Emoji_Check_Result
   with
     Global => null,
     Post =>
       (if Remote_Emoji_Accepted (Check_Remote_Emoji'Result) then
          Is_Remote_Emoji_Tag_Name (Name)
          and then Is_Remote_Emoji_URL_Safe (URL)
          and then Is_Remote_Emoji_Content_Type (Content_Type)
          and then Body_Length in 1 .. Max_Remote_Emoji_Bytes);
end Stabbypossum_Remote_Emoji_Helpers;
