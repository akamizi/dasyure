with Stabbypossum_Feed_Parser;

package Stabbypossum_WordPress_Feed_Parser is
   subtype Text is Stabbypossum_Feed_Parser.Text;

   --  Parse the bounded JSON array returned by WordPress /wp/v2/posts.
   --  Only the local response body is inspected; linked pages are never
   --  fetched. Unknown fields are ignored.
   procedure Parse
     (Document : String;
      Result   : out Stabbypossum_Feed_Parser.Parsed_Feed;
      Success  : out Boolean;
      Error    : out Text);
end Stabbypossum_WordPress_Feed_Parser;
