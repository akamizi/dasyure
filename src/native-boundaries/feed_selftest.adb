with Ada.Text_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Stabbypossum_Feed_Parser;
with Stabbypossum_Feed_Helpers;
with Stabbypossum_WordPress_Feed_Parser;

procedure Feed_Selftest is
   use type Stabbypossum_Feed_Helpers.Feed_Kind;
   Parsed : Stabbypossum_Feed_Parser.Parsed_Feed;
   Success : Boolean;
   Error : Unbounded_String;
   Valid_Post : constant String :=
     "{""id"":42,""title"":{""rendered"":""<b>Titolo</b>""},"
     & """link"":""https://example.test/article"","
     & """excerpt"":{""rendered"":""<p>Sottotitolo intero</p>""},"
     & """content"":{""rendered"":""<p>Contenuto</p>""}}";
begin
   Stabbypossum_WordPress_Feed_Parser.Parse
     ("[null,17," & Valid_Post & "]", Parsed, Success, Error);
   pragma Assert (Success and Length (Error) = 0);
   pragma Assert (Parsed.Kind = Stabbypossum_Feed_Helpers.WordPress_JSON_Feed);
   pragma Assert (Natural (Parsed.Entries.Length) = 1);
   pragma Assert (To_String (Parsed.Entries (1).Identity) = "42");
   pragma Assert (To_String (Parsed.Entries (1).Title) = "Titolo");
   pragma Assert (To_String (Parsed.Entries (1).Summary) = "Sottotitolo intero");
   Stabbypossum_WordPress_Feed_Parser.Parse ("{}", Parsed, Success, Error);
   pragma Assert (not Success and Parsed.Entries.Is_Empty);
   pragma Assert (To_String (Error) = "unsupported-feed-format");
   Stabbypossum_WordPress_Feed_Parser.Parse ("[]", Parsed, Success, Error);
   pragma Assert (not Success and To_String (Error) = "feed-has-no-entries");
   Stabbypossum_WordPress_Feed_Parser.Parse
     ("[" & Valid_Post & "] trailing", Parsed, Success, Error);
   pragma Assert (not Success and Parsed.Entries.Is_Empty);
   Stabbypossum_WordPress_Feed_Parser.Parse
     ("[{""id"":1,""id"":2}]", Parsed, Success, Error);
   pragma Assert (not Success and To_String (Error) = "feed-json-invalid");
   Stabbypossum_WordPress_Feed_Parser.Parse
     ([1 .. 65 => '['] & "0" & [1 .. 65 => ']'], Parsed, Success, Error);
   pragma Assert (not Success and Parsed.Entries.Is_Empty);
   Stabbypossum_WordPress_Feed_Parser.Parse
     ([1 .. 1_048_577 => ' '], Parsed, Success, Error);
   pragma Assert (not Success and To_String (Error) = "feed-size-rejected");
   -- RSS/Atom parsing now runs on the native libxml2 SAX bridge
   -- (Native_XML_SAX); XMLAda is gone. External entities must still never
   -- be resolved and every DTD must still be rejected outright.
   Stabbypossum_Feed_Parser.Parse
     ("<rss version=""2.0""><channel><title>Feed</title><item>"
      & "<guid>one</guid><title>Title</title><link>https://example.test/one</link>"
      & "<description>Summary</description></item></channel></rss>",
      Parsed, Success, Error);
   pragma Assert (Success and Natural (Parsed.Entries.Length) = 1);
   pragma Assert (To_String (Parsed.Entries (1).Identity) = "one");
   pragma Assert (To_String (Parsed.Entries (1).URL) = "https://example.test/one");
   Stabbypossum_Feed_Parser.Parse
     ("<rss version=""2.0""><channel><title>Feed</title>"
      & "<item><guid>one</guid><title>First</title>"
      & "<link>https://example.test/one</link></item>"
      & "<item><guid>two</guid><title>Second</title>"
      & "<link>https://example.test/two</link></item>"
      & "</channel></rss>",
      Parsed, Success, Error);
   pragma Assert (Success and Natural (Parsed.Entries.Length) = 2);
   pragma Assert (To_String (Parsed.Entries (1).Identity) = "one");
   pragma Assert (To_String (Parsed.Entries (2).Identity) = "two");
   Stabbypossum_Feed_Parser.Parse
     ("<feed xmlns=""http://www.w3.org/2005/Atom""><title>Feed</title>"
      & "<entry><id>tag:example.test,1</id><title>Atom Title</title>"
      & "<link href=""https://example.test/atom-one"" rel=""alternate""/>"
      & "<summary>Atom summary</summary></entry></feed>",
      Parsed, Success, Error);
   pragma Assert (Success and Natural (Parsed.Entries.Length) = 1);
   pragma Assert (Parsed.Kind = Stabbypossum_Feed_Helpers.Atom_Feed);
   pragma Assert (To_String (Parsed.Entries (1).Identity) = "tag:example.test,1");
   pragma Assert (To_String (Parsed.Entries (1).Title) = "Atom Title");
   pragma Assert
     (To_String (Parsed.Entries (1).URL) = "https://example.test/atom-one");
   pragma Assert (To_String (Parsed.Entries (1).Summary) = "Atom summary");
   Stabbypossum_Feed_Parser.Parse
     ("<!DOCTYPE rss [<!ENTITY x SYSTEM ""file:///etc/passwd"">]>"
      & "<rss version=""2.0""><channel><title>&x;</title></channel></rss>",
      Parsed, Success, Error);
   pragma Assert (not Success and To_String (Error) = "feed-dtd-rejected");
   Stabbypossum_Feed_Parser.Parse
     ("<rss version=""2.0""><channel><title>Broken</channel></rss>",
      Parsed, Success, Error);
   pragma Assert (not Success and To_String (Error) = "feed-xml-invalid");
   Ada.Text_IO.Put_Line ("native WordPress/RSS/Atom parser selftest: OK");
end Feed_Selftest;
