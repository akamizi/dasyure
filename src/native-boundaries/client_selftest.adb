with Ada.Text_IO;
with Native_HTTP_Client; use Native_HTTP_Client;
with HTTP_Limits;
with Stabbypossum_HTTP_Fields;
procedure Client_Selftest is
   Buffer : String (7 .. 70);
   Last, HTTP_Status : Natural;
   Status : Result;
   Headers : Stabbypossum_HTTP_Fields.List;
   Response_Headers : aliased Stabbypossum_HTTP_Fields.List;
   CRLF : constant String := ASCII.CR & ASCII.LF;
   Added : Stabbypossum_HTTP_Fields.Add_Result;
   use type Stabbypossum_HTTP_Fields.Add_Result;
begin
   Stabbypossum_HTTP_Fields.Parse_Response
     ("HTTP/1.1 100 Continue" & CRLF & "X-Intermediate: discard" & CRLF & CRLF
      & "HTTP/2 200" & CRLF & "Content-Type: application/json" & CRLF
      & "Set-Cookie: first=1" & CRLF & "Set-Cookie: second=2" & CRLF
      & "ETag:" & ASCII.HT & "opaque-value  " & CRLF & CRLF,
      Response_Headers, Added);
   pragma Assert (Added = Stabbypossum_HTTP_Fields.Added);
   pragma Assert (Stabbypossum_HTTP_Fields.Count (Response_Headers) = 4);
   pragma Assert (Stabbypossum_HTTP_Fields.Occurrences (Response_Headers, "set-cookie") = 2);
   pragma Assert (Stabbypossum_HTTP_Fields.Get_Values (Response_Headers, "etag") = "opaque-value");
   pragma Assert (Stabbypossum_HTTP_Fields.Occurrences (Response_Headers, "x-intermediate") = 0);
   Stabbypossum_HTTP_Fields.Parse_Response
     ("HTTP/1.1 200 OK" & CRLF & "Valid: yes" & CRLF & "invalid" & CRLF,
      Response_Headers, Added);
   pragma Assert (Added = Stabbypossum_HTTP_Fields.Invalid_Header);
   pragma Assert (Stabbypossum_HTTP_Fields.Count (Response_Headers) = 0);
   Request_IPv6 ("example.org", "/", [16 => 1, others => 0], 80, False, Get,
                "", "text/plain", 100, Buffer, Last, HTTP_Status, Status);
   pragma Assert (Status = Forbidden_Address and Last = 0 and HTTP_Status = 0);
   Request_IPv6 ("example.org", "/", [1 => 16#FC#, others => 0], 80, False, Get,
                "", "text/plain", 100, Buffer, Last, HTTP_Status, Status,
                Allow_Test_Loopback => True);
   pragma Assert (Status = Forbidden_Address and Last = 0);
   Request ("example.org", "/", [127, 0, 0, 1], 80, False, Get,
            "", "", 0, Buffer, Last, HTTP_Status, Status);
   pragma Assert (Status = Forbidden_Address and Last = 0);
   Request ("example.org", "/", [127, 0, 0, 1], 80, False, Get,
            "", "", 180_000, Buffer, Last, HTTP_Status, Status);
   pragma Assert (Status = Forbidden_Address and Last = 0);
   Stabbypossum_HTTP_Fields.Parse_Response
     ("HTTP/1.1 200 OK" & ASCII.LF, Response_Headers, Added);
   pragma Assert (Added = Stabbypossum_HTTP_Fields.Invalid_Header);
   Stabbypossum_HTTP_Fields.Parse_Response
     ("HTTP/1.1 200 OK" & CRLF & "X-Test: a" & Character'Val (0) & "b" & CRLF,
      Response_Headers, Added);
   pragma Assert (Added = Stabbypossum_HTTP_Fields.Invalid_Header);
   -- No HTTP traffic: these cases must all terminate before calling curl.
   pragma Assert (not HTTP_Limits.Target_OK (""));
   pragma Assert (not HTTP_Limits.Target_OK ("/x#fragment"));
   pragma Assert (not HTTP_Limits.Host_OK ("example.org:80"));
   pragma Assert (not HTTP_Limits.Field_OK ("text/plain" & ASCII.LF));
   pragma Assert (not HTTP_Limits.Fits (Natural'Last, 1, Natural'Last));
   Request ("example.org", "/", [127, 0, 0, 1], 80, False, Get,
            "", "text/plain", 100, Buffer, Last, HTTP_Status, Status);
   pragma Assert (Status = Forbidden_Address and Last = 0 and HTTP_Status = 0);
   Request ("example.org", "/", [192, 168, 2, 11], 80, False, Get,
            "", "text/plain", 100, Buffer, Last, HTTP_Status, Status);
   pragma Assert (Status = Forbidden_Address and Last = 0);
   Request ("example.org", "/", [8, 8, 8, 8], 80, False, Get,
            "unexpected body", "text/plain", 100, Buffer, Last, HTTP_Status, Status);
   pragma Assert (Status = Invalid_Input and Last = 0);
   pragma Assert (for all Ch of Buffer => Ch = Character'Val (0));
   Stabbypossum_HTTP_Fields.Try_Add (Headers, "Signature", "keyId=""https://example.org/u#key""", Added);
   pragma Assert (Added = Stabbypossum_HTTP_Fields.Added);
   Stabbypossum_HTTP_Fields.Try_Add (Headers, "X-Unsafe", "a" & ASCII.LF & "b", Added);
   pragma Assert (Added = Stabbypossum_HTTP_Fields.Invalid_Header);
   Request ("example.org", "/", [127, 0, 0, 1], 80, False, Post,
            "{}", "application/activity+json", 100, Buffer, Last, HTTP_Status, Status,
            Headers => Headers, Response_Headers => Response_Headers'Access);
   pragma Assert (Status = Forbidden_Address and Last = 0);
   pragma Assert (Stabbypossum_HTTP_Fields.Count (Response_Headers) = 0);
   Ada.Text_IO.Put_Line ("client policy selftest PASS (no network requests)");
end Client_Selftest;
