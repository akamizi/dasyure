--  A feed whose entries are HTML carries their characters as references
--  (a Forgejo release feed writes &#34; for a quote): the imported text
--  has the characters, not "& 34;".

with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_Escaping_Helpers;
with Stabbypossum_Feed_Parser;

procedure Stabbypossum_Feed_Entities_Selftest is

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Decode (Value : String) return String
     renames Stabbypossum_Escaping_Helpers.Decode_HTML_Entities;

   Parsed  : Stabbypossum_Feed_Parser.Parsed_Feed;
   Success : Boolean;
   Error   : Unbounded_String;
begin
   Check (Decode ("1.4.31 &#34;TANTO&#34; gives an account&#39;s key")
          = "1.4.31 ""TANTO"" gives an account's key",
          "decimal references");
   Check (Decode ("&#x27;a&#X27;") = "'a'", "hexadecimal references");
   Check (Decode ("a &amp; b &lt;c&gt; &quot;d&quot; &apos;e&apos;&nbsp;f")
          = "a & b <c> ""d"" 'e' f", "named references");
   Check (Decode ("caff&#232;") = "caff" & Character'Val (16#C3#)
          & Character'Val (16#A8#), "two-byte UTF-8");
   Check (Decode ("&#8364;") = Character'Val (16#E2#) & Character'Val (16#82#)
          & Character'Val (16#AC#), "three-byte UTF-8");
   Check (Decode ("&#128512;") = Character'Val (16#F0#) & Character'Val (16#9F#)
          & Character'Val (16#98#) & Character'Val (16#80#), "four-byte UTF-8");
   Check (Decode ("AT&T &copy; &#0; &#xD800; &#1114112; &#12a; & ;")
          = "AT&T &copy; &#0; &#xD800; &#1114112; &#12a; & ;",
          "anything else after '&' stays");
   Check (Decode ("") = "", "empty");

   Stabbypossum_Feed_Parser.Parse
     ("<rss version=""2.0""><channel><title>Releases &amp;#34;x&amp;#34;</title>"
      & "<item><guid>one</guid><title>Stabbypossum 1.4.31 &amp;#34;TANTO&amp;#34;</title>"
      & "<link>https://example.test/one</link>"
      & "<description>&lt;p&gt;An account&amp;#39;s key&lt;/p&gt;</description>"
      & "</item></channel></rss>",
      Parsed, Success, Error);
   Check (Success, "the feed parses: " & To_String (Error));
   if Success then
      Check (To_String (Parsed.Title) = "Releases ""x""", "feed title");
      Check (To_String (Parsed.Entries (1).Title)
             = "Stabbypossum 1.4.31 ""TANTO""", "entry title");
      Check (To_String (Parsed.Entries (1).Summary) = "An account's key",
             "entry summary");
   end if;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("feed entities selftest OK");
   else
      Ada.Text_IO.Put_Line ("feed entities selftest FAILED:" & Failures'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Feed_Entities_Selftest;
