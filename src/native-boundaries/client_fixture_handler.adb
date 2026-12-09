with Native_HTTP_Client;
with Stabbypossum_HTTP_Request;
with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Fields;
with Native_HTTP_Fetch;
with Ada.Streams;
with Ada.Containers;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Stabbypossum_Feed_Parser;
with Native_HTTP_XML;
package body Client_Fixture_Handler is
   Target_Port : Positive := 1;
   package Requests renames Stabbypossum_HTTP_Request;
   package Replies renames Stabbypossum_HTTP_Response;
   package Fields renames Stabbypossum_HTTP_Fields;
   procedure Configure (Port : Positive) is
   begin
      Target_Port := Port;
   end Configure;
   function Target (Input : Native_HTTP_Server.Request) return Native_HTTP_Server.Response is
      Output : Native_HTTP_Server.Response;
   begin
      if Requests.URI (Input) = "/xml" then
         Output := Replies.Build ("application/rss+xml",
           "<?xml version=""1.0"" encoding=""UTF-8""?><rss version=""2.0""><channel>"
           & "<title>Fixture</title><item><guid>one</guid><title>Caffè</title>"
           & "<link>https://example.org/one</link><description>Résumé</description></item>"
           & "<item><guid>two</guid><title>Later</title><description>"
           & String'(1 .. 262_144 => 'x') & "</description></item></channel></rss>");
      elsif Requests.URI (Input) = "/stream" then
         Output := Replies.Build ("text/plain", String'(1 .. 262_144 => 'x'));
      elsif Requests.URI (Input) = "/redirect" then
         Output := Replies.Build ("text/plain", "stay", 302);
         Replies.Add_Header (Output, "Location", "http://127.0.0.1:1/forbidden");
      elsif Requests.URI (Input) = "/slow" then
         delay 0.2;
         Output := Replies.Build ("text/plain", "late");
      elsif Requests.URI (Input) = "/overflow" then
         Output := Replies.Build ("text/plain", String'(1 .. 65 => 'x'));
      elsif Requests.URI (Input) = "/body" then
         Output := Replies.Build ("application/octet-stream", Requests.Payload (Input));
      else
         Output := Replies.Build ("text/plain", Requests.Method (Input) & " " &
           Requests.Request_Target (Input) & ASCII.LF & Requests.Header (Input, "Signature"));
      end if;
      Replies.Add_Header (Output, "Set-Cookie", "one=1");
      Replies.Add_Header (Output, "Set-Cookie", "two=2");
      Replies.Add_Header (Output, "ETag", """fixture""");
      return Output;
   end Target;

   function Gateway (Input : Native_HTTP_Server.Request) return Native_HTTP_Server.Response is
      use Native_HTTP_Client;
      use type Fields.Add_Result;
      Mode : constant String := Requests.Parameter (Input, "case");
      Path : constant String :=
        (if Mode = "xml" then "/xml"
         elsif Mode = "fetch" then "/probe"
         elsif Mode in "stream" | "early" then "/stream"
         elsif Mode = "post" then "/body"
         elsif Mode = "overflow" then "/overflow"
         elsif Mode = "redirect" then "/redirect"
         elsif Mode = "timeout" then "/slow"
         else "/a%2Fb?q=x%20y");
      Verb : constant Method := (if Mode = "post" then Post elsif Mode = "head" then Head else Get);
      Buffer : String (7 .. 70);
      Last, HTTP_Status : Natural;
      Outcome : Result;
      Headers : Fields.List;
      Response_Headers : aliased Fields.List;
      Added : Fields.Add_Result;
      Signature : constant String := "keyId=""test"",signature=""abc==""";
      Reader : aliased Stream;
   begin
      Fields.Try_Add (Headers, "Signature", Signature, Added);
      pragma Assert (Added = Fields.Added);
      if Mode = "fetch" then
         declare
            Raw : constant Native_HTTP_Fetch.Outcome := Native_HTTP_Fetch.Fetch
              ("http://xeno.localhost.localdomain:" &
               Ada.Strings.Fixed.Trim (Positive'Image (Target_Port), Ada.Strings.Both) & Path,
               Get, Headers, "", "", 2_000, Buffer'Length, Allow_Test_Loopback => True);
         begin
            pragma Assert (Raw.Status = OK and Raw.HTTP_Status = 200,
                           Result'Image (Raw.Status) & Natural'Image (Raw.HTTP_Status));
            pragma Assert (Fields.Occurrences (Raw.Headers, "set-cookie") = 2);
            return Replies.Build ("text/plain", "PASS " & Mode);
         end;
      end if;
      Request ("fixture.invalid", Path, [127, 0, 0, 1], Target_Port,
        False, Verb, (if Mode = "post" then "A" & ASCII.NUL & "B" else ""),
        "application/octet-stream", (if Mode = "timeout" then 20 else 2_000),
        Buffer, Last, HTTP_Status, Outcome, Allow_Test_Loopback => True,
        Headers => Headers, Response_Headers => Response_Headers'Access,
        Sink => (if Mode in "stream" | "early" | "xml" then Reader'Access else null));
      if Mode = "xml" then
         declare
            Source : Native_HTTP_XML.HTTP_Input (Reader'Access);
            Parsed : Stabbypossum_Feed_Parser.Parsed_Feed;
            Success : Boolean;
            Error : Ada.Strings.Unbounded.Unbounded_String;
            use type Ada.Containers.Count_Type;
         begin
            pragma Assert (Outcome = OK and HTTP_Status = 200);
            Native_HTTP_XML.Initialize (Source);
            Stabbypossum_Feed_Parser.Parse_Stream (Source, 1, Parsed, Success, Error);
            pragma Assert (Success, Ada.Strings.Unbounded.To_String (Error));
            pragma Assert (Parsed.Entries.Length = 1);
            pragma Assert (Ada.Strings.Unbounded.To_String (Parsed.Entries.First_Element.Title) = "Caffè");
            Source.Close;
            return Replies.Build ("text/plain", "PASS xml");
         end;
      end if;
      if Mode in "stream" | "early" then
         declare
            use Ada.Streams;
            Chunk : Stream_Element_Array (1 .. 4096);
            End_At : Stream_Element_Offset;
            Total : Natural := 0;
         begin
            pragma Assert (Outcome = OK and HTTP_Status = 200);
            loop
               Read_Some (Reader, Chunk, End_At);
               exit when End_At < 1;
               pragma Assert (for all Byte of Chunk (1 .. End_At) => Byte = Character'Pos ('x'));
               Total := Total + Natural (End_At);
               exit when Mode = "early";
            end loop;
            pragma Assert (Total = (if Mode = "early" then 4096 else 262_144));
            return Replies.Build ("text/plain", "PASS " & Mode);
         end;
      end if;
      if Mode = "overflow" then
         pragma Assert (Outcome = Response_Too_Large and Last = 0);
      elsif Mode = "timeout" then
         pragma Assert (Outcome = Timed_Out and Last = 0);
      else
         pragma Assert (Outcome = OK);
         pragma Assert (Fields.Occurrences (Response_Headers, "set-cookie") = 2);
         pragma Assert (Fields.Get_Values (Response_Headers, "etag") = """fixture""");
         pragma Assert (HTTP_Status = (if Mode = "redirect" then 302 else 200));
         if Mode = "post" then
            pragma Assert (Buffer (Buffer'First .. Buffer'First + Last - 1) = "A" & ASCII.NUL & "B");
         elsif Mode = "head" then
            pragma Assert (Last = 0);
         elsif Mode = "redirect" then
            pragma Assert (Buffer (Buffer'First .. Buffer'First + Last - 1) = "stay");
         else
            pragma Assert (Buffer (Buffer'First .. Buffer'First + Last - 1) =
              "GET /a%2Fb?q=x%20y" & ASCII.LF & Signature);
         end if;
      end if;
      return Replies.Build ("text/plain", "PASS " & Mode);
   end Gateway;
end Client_Fixture_Handler;
