with Stabbypossum_HTTP_Request;
with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Attachments;
with Stabbypossum_FS;
with Ada.Directories;
with Ada.Strings.Unbounded;
package body Server_Fixture_Handler is
   function Process (Input : Native_HTTP_Server.Request) return Native_HTTP_Server.Response is
      Output : Native_HTTP_Server.Response;
      package Replies renames Stabbypossum_HTTP_Response;
      package Requests renames Stabbypossum_HTTP_Request;
      procedure Header (Name, Value : String) is
      begin
         Replies.Add_Header (Output, Name, Value);
      end Header;
   begin
      if Requests.Request_Target (Input) = "/throw" then
         raise Constraint_Error with "intentional fixture failure";
      end if;
      if Requests.URI (Input) = "/upload" or else Requests.URI (Input) = "/upload-throw" then
         declare
            package Files renames Stabbypossum_HTTP_Attachments;
            List : constant Files.List := Requests.Attachments (Input);
         begin
            pragma Assert (Files.Count (List) = 1);
            pragma Assert (Requests.Parameter (Input, "caption") = "hello");
            declare
               File : constant Files.Element := Files.Get (List, 1);
               Path : constant String := Files.Local_Filename (File);
            begin
               pragma Assert (Files.Content_Id (File) = "image");
               pragma Assert (Files.Filename (File) = "../../hostile.bin");
               pragma Assert (Files.Content_Type (File) = "application/octet-stream");
               pragma Assert (Stabbypossum_FS.Read_Raw_File_Under
                 (Ada.Directories.Containing_Directory (Path), Path) = "A" & ASCII.NUL & "B");
               pragma Assert (Requests.HTTP_Version (Input) = "HTTP/1.1");
            end;
            if Requests.URI (Input) = "/upload-throw" then
               raise Constraint_Error with "intentional uploaded fixture failure";
            end if;
            return Replies.Build ("text/plain", "uploaded");
         end;
      end if;
      if Requests.Request_Target (Input) = "/large" then
         declare
            Bytes : Ada.Strings.Unbounded.Unbounded_String;
            Block : constant String (1 .. 65_536) := (others => 'x');
         begin
            for Index in 1 .. 272 loop
               Ada.Strings.Unbounded.Append (Bytes, Block);
            end loop;
            Output := Replies.Build ("application/octet-stream", Bytes);
         end;
      elsif Requests.Request_Target (Input) = "/body" then
         Output := Replies.Build ("text/plain; charset=utf-8", Requests.Payload (Input));
      else
         Output := Replies.Build
           ("text/plain; charset=utf-8", Requests.Method (Input) & " " &
              Requests.Request_Target (Input) & ASCII.LF & Requests.Header (Input, "x-fixture"));
      end if;
      Header ("Set-Cookie", "one=1; HttpOnly");
      Header ("Set-Cookie", "two=2; Secure");
      -- Application compression supplies this header too. MHD must own the
      -- wire framing without rejecting an otherwise valid response.
      Replies.Set_Content_Length (Output);
      return Output;
   end Process;
end Server_Fixture_Handler;
