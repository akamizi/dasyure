with Stabbypossum_String_Helpers;

package Stabbypossum_HTTP_Out_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_URL_Length          : constant Natural := 4096;
   Max_Header_Value_Length : constant Natural := 8192;
   Max_Content_Type_Length : constant Natural := 256;
   Max_JSON_Body_Length    : constant Natural := 1_048_576;
   --  What we fetch, not what is sent to us: a collection page is many
   --  activities at once.  A Lemmy community's outbox is its last fifty
   --  posts in full, 150 to 300 KB; with the inbox's 256 KiB here it
   --  was refused, so following a community never brought its posts.
   Max_Activity_JSON_Body_Length : constant Natural := 4_194_304;
   Max_HTML_Body_Length    : constant Natural := 2_097_152;
   Max_RSS_Body_Length     : constant Natural := 2_097_152;
   Max_Text_Body_Length    : constant Natural := 1_048_576;
   Max_Delivery_Body_Length : constant Natural := 65_536;

   type Response_Kind is
     (Delivery_Response,
      Activity_JSON_Response,
      Webfinger_JSON_Response,
      Generic_JSON_Response,
      HTML_Response,
      RSS_Response,
      Feed_Response,
      Text_Response);

   function Has_Control_Character (Value : String) return Boolean
     with Global => null;

   function Has_Unsafe_URL_Character (Value : String) return Boolean
     with Global => null;

   function Has_Dangerous_Percent_Encoding (Value : String) return Boolean
     with Global => null;

   function Has_Authority_Userinfo (URL : String) return Boolean
     with Global => null;

   function Has_Path_Traversal (URL : String) return Boolean
     with Global => null;

   function Is_Safe_Remote_URL (URL : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Safe_Remote_URL'Result then
            URL'Length in 8 .. Max_URL_Length
            and then Stabbypossum_String_Helpers.Is_HTTP_URL (URL)
            and then not Has_Unsafe_URL_Character (URL)
            and then not Has_Dangerous_Percent_Encoding (URL)
            and then not Has_Authority_Userinfo (URL)
            and then not Has_Path_Traversal (URL));

   function Is_Safe_Header_Value
     (Value : String;
      Limit : Natural := Max_Header_Value_Length) return Boolean
     with Global => null;

   function Is_JSON_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_Activity_JSON_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_HTML_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_RSS_Content_Type (Value : String) return Boolean
     with Global => null;

   function Is_Text_Content_Type (Value : String) return Boolean
     with Global => null;

   function Max_Body_Length (Kind : Response_Kind) return Natural
     with Global => null;

   function Is_Trusted_Response
     (Status       : Integer;
      Content_Type : String;
      Body_Length  : Natural;
      Kind         : Response_Kind) return Boolean
     with Global => null;
end Stabbypossum_HTTP_Out_Helpers;
