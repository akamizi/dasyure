--  The HTTP server refuses bodies over the per-route/per-type cap before
--  buffering them: declared Content-Length gets an immediate 413 from the
--  admission callback, a chunked body is read and discarded past the cap
--  without growing the buffer and answered 413, and multipart is refused
--  with 415 everywhere except the endpoints that consume uploaded files.
--  None of those requests reaches the application handler.

with Ada.Command_Line;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.Sockets;

with Native_HTTP_Server;
with Dasyure_HTTP_In_Helpers;
with Body_Limit_Fixture;

procedure Dasyure_HTTP_Body_Limit_Selftest is
   use Ada.Strings.Unbounded;
   use GNAT.Sockets;
   use type Ada.Streams.Stream_Element_Offset;

   CRLF : constant String := ASCII.CR & ASCII.LF;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Image (Value : Natural) return String is
     (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));

   Port_Number : Natural := 0;
   Upload_Root : constant String := Ada.Command_Line.Argument (1);

   task Server_Task is
      entry Ready (P : out Natural; OK : out Boolean);
      entry Finish;
   end Server_Task;

   task body Server_Task is
      Server : Native_HTTP_Server.Server;
      Started : Boolean := False;
      Running : Boolean := False;
   begin
      Native_HTTP_Server.Start
        (Server, Body_Limit_Fixture.Handle'Access, Started,
         Max_Body_Bytes => Dasyure_HTTP_In_Helpers.Max_Multipart_Length,
         Upload_Root => Upload_Root);
      accept Ready (P : out Natural; OK : out Boolean) do
         P := Native_HTTP_Server.Port (Server);
         OK := Started;
      end Ready;
      if Started then
         loop
            select
               accept Finish do
                  Native_HTTP_Server.Stop (Server);
               end Finish;
               exit;
            else
               Native_HTTP_Server.Poll (Server, Running, Wait_MS => 5);
               if not Running then
                  Native_HTTP_Server.Stop (Server);
                  exit;
               end if;
            end select;
         end loop;
      else
         accept Finish;
      end if;
   end Server_Task;

   procedure Send_All (Sock : Socket_Type; Text : String) is
      Buffer : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Text'Length));
   begin
      for Index in Text'Range loop
         Buffer (Ada.Streams.Stream_Element_Offset
                   (Index - Text'First + 1)) := Character'Pos (Text (Index));
      end loop;
      declare
         From : Ada.Streams.Stream_Element_Offset := Buffer'First;
         Sent : Ada.Streams.Stream_Element_Offset;
      begin
         while From <= Buffer'Last loop
            Send_Socket (Sock, Buffer (From .. Buffer'Last), Sent);
            exit when Sent < From;
            From := Sent + 1;
         end loop;
      end;
   exception
      when Socket_Error => null;  --  server answered early and closed
   end Send_All;

   procedure Send_Filler (Sock : Socket_Type; Count : Natural) is
      Block : constant String (1 .. 4_096) := (others => 'x');
      Left  : Natural := Count;
   begin
      while Left > 0 loop
         declare
            Take : constant Natural := Natural'Min (Left, Block'Length);
         begin
            Send_All (Sock, Block (1 .. Take));
         end;
         Left := Left - Natural'Min (Left, Block'Length);
      end loop;
   end Send_Filler;

   procedure Exchange
     (Request : String; Expected : Natural; Label : String)
   is
      Sock : Socket_Type;
      Reply : Unbounded_String;
      Buffer : Ada.Streams.Stream_Element_Array (1 .. 4_096);
      Last : Ada.Streams.Stream_Element_Offset;
      Status : Natural := 0;
   begin
      Create_Socket (Sock);
      Set_Socket_Option (Sock, Socket_Level, (Receive_Timeout, 3.0));
      Connect_Socket
        (Sock, (Family_Inet, Inet_Addr ("127.0.0.1"), Port_Type (Port_Number)));
      Send_All (Sock, Request);
      loop
         Receive_Socket (Sock, Buffer, Last);
         exit when Last < Buffer'First;
         for Index in Buffer'First .. Last loop
            Append (Reply, Character'Val (Buffer (Index)));
         end loop;
         exit when Ada.Strings.Fixed.Index (To_String (Reply), CRLF & CRLF) > 0;
      end loop;
      Close_Socket (Sock);

      declare
         Text : constant String := To_String (Reply);
         First_Space : constant Natural := Ada.Strings.Fixed.Index (Text, " ");
      begin
         if First_Space > 0 and then First_Space < Text'Last then
            declare
               Second_Space : constant Natural :=
                 Ada.Strings.Fixed.Index
                   (Text (First_Space + 1 .. Text'Last), " ");
               Stop : constant Natural :=
                 (if Second_Space = 0 then Text'Last else Second_Space - 1);
            begin
               Status := Natural'Value
                 (Text (First_Space + 1 .. Stop));
            end;
         end if;
      end;
      Check (Status = Expected,
             Label & ": status" & Natural'Image (Status)
             & ", expected" & Natural'Image (Expected));
   exception
      when Error : others =>
         Check (False, Label & ": " & Ada.Command_Line.Command_Name
                & " " & Ada.Exceptions.Exception_Name (Error));
   end Exchange;

   function Request
     (Method, Target, Content_Type : String; Body_Length : Natural) return String
   is
      Head : constant String :=
        Method & " " & Target & " HTTP/1.1" & CRLF
        & "Host: fixture.invalid" & CRLF
        & "Connection: close" & CRLF
        & "Content-Type: " & Content_Type & CRLF
        & "Content-Length: " & Image (Body_Length) & CRLF & CRLF;
   begin
      return Head;
   end Request;

   function Direct
     (Method, Target, Content_Type : String; Payload : String) return String
   is
      Head : constant String :=
        Method & " " & Target & " HTTP/1.1" & CRLF
        & "Host: fixture.invalid" & CRLF
        & "Connection: close" & CRLF
        & "Content-Type: " & Content_Type & CRLF
        & "Content-Length: " & Image (Payload'Length) & CRLF & CRLF;
   begin
      return Head & Payload;
   end Direct;
begin
   declare
      OK : Boolean;
   begin
      Server_Task.Ready (Port_Number, OK);
      Check (OK and then Port_Number > 0, "server started");
   end;

   --  Requests whose declared or streamed body crosses a cap, plus
   --  multipart requests on refused and allowed endpoints.
   declare
      Sock : Socket_Type;
      Reply : Unbounded_String;
      Buffer : Ada.Streams.Stream_Element_Array (1 .. 4_096);
      Last : Ada.Streams.Stream_Element_Offset;
      Status : Natural := 0;
      procedure Open is
      begin
         Create_Socket (Sock);
         Set_Socket_Option (Sock, Socket_Level, (Receive_Timeout, 3.0));
         Connect_Socket
           (Sock, (Family_Inet, Inet_Addr ("127.0.0.1"),
                  Port_Type (Port_Number)));
      end Open;
      procedure Read_Status (Label : String; Expected : Natural) is
      begin
         loop
            Receive_Socket (Sock, Buffer, Last);
            exit when Last < Buffer'First;
            for Index in Buffer'First .. Last loop
               Append (Reply, Character'Val (Buffer (Index)));
            end loop;
            exit when Ada.Strings.Fixed.Index (To_String (Reply), CRLF & CRLF) > 0;
         end loop;
         declare
            Text : constant String := To_String (Reply);
            First_Space : constant Natural := Ada.Strings.Fixed.Index (Text, " ");
            Stop : Natural := 0;
         begin
            if First_Space > 0 and then First_Space < Text'Last then
               declare
                  Second_Space : constant Natural :=
                    Ada.Strings.Fixed.Index
                      (Text (First_Space + 1 .. Text'Last), " ");
               begin
                  Stop := (if Second_Space = 0 then Text'Last else Second_Space - 1);
                  Status := Natural'Value (Text (First_Space + 1 .. Stop));
               end;
            end if;
         end;
         Close_Socket (Sock);
         Check (Status = Expected,
                Label & ": status" & Natural'Image (Status)
                & ", expected" & Natural'Image (Expected));
      end Read_Status;
   begin
      --  ActivityPub inbox with 256 KiB + 1 bytes declared.
      Open;
      Send_All (Sock, Request ("POST", "/inbox",
        "application/activity+json", 262_145));
      Send_Filler (Sock, 262_145);
      Read_Status ("inbox over ActivityPub cap", 413);

      --  Generic JSON API with 1 MiB + 1 bytes declared.
      Reply := Null_Unbounded_String;
      Status := 0;
      Open;
      Send_All (Sock, Request ("POST", "/api/v1/statuses",
        "application/json", 1_048_577));
      Send_Filler (Sock, 1_048_577);
      Read_Status ("API over JSON cap", 413);

      --  Chunked generic JSON over the cap: the cap is enforced while
      --  reading, and the excess is discarded without being buffered.
      Reply := Null_Unbounded_String;
      Status := 0;
      Open;
      Send_All (Sock,
        "POST /api/v1/statuses HTTP/1.1" & CRLF
        & "Host: fixture.invalid" & CRLF
        & "Connection: close" & CRLF
        & "Content-Type: application/json" & CRLF
        & "Transfer-Encoding: chunked" & CRLF & CRLF);
      for Index in 1 .. 257 loop
         Send_All (Sock, "1000" & CRLF);
         Send_Filler (Sock, 4_096);
         Send_All (Sock, CRLF);
      end loop;
      Send_All (Sock, "0" & CRLF & CRLF);
      Read_Status ("chunked API over JSON cap", 413);

      --  Multipart outside the upload endpoints is refused with 415.
      Exchange (Direct ("POST", "/api/v1/statuses", "multipart/form-data; boundary=xyz",
        "--xyz" & CRLF
        & "Content-Disposition: form-data; name=""field""" & CRLF & CRLF
        & "value" & CRLF & "--xyz--" & CRLF), 415,
        "multipart statuses refused");
      Exchange (Direct ("POST", "/inbox", "multipart/form-data; boundary=xyz",
        "--xyz" & CRLF
        & "Content-Disposition: form-data; name=""field""" & CRLF & CRLF
        & "value" & CRLF & "--xyz--" & CRLF), 415,
        "multipart inbox refused");

      --  The upload endpoints accept multipart.
      Exchange (Direct ("POST", "/api/v1/media", "multipart/form-data; boundary=xyz",
        "--xyz" & CRLF
        & "Content-Disposition: form-data; name=""description""" & CRLF & CRLF
        & "value" & CRLF & "--xyz--" & CRLF), 200,
        "media multipart accepted");
      Exchange (Direct ("PATCH", "/api/v1/accounts/update_credentials",
        "multipart/form-data; boundary=xyz",
        "--xyz" & CRLF
        & "Content-Disposition: form-data; name=""display_name""" & CRLF & CRLF
        & "value" & CRLF & "--xyz--" & CRLF), 200,
        "update_credentials multipart accepted");
      Exchange (Direct ("POST", "/alice/admin/settings/profile",
        "multipart/form-data; boundary=xyz",
        "--xyz" & CRLF
        & "Content-Disposition: form-data; name=""display_name""" & CRLF & CRLF
        & "value" & CRLF & "--xyz--" & CRLF), 200,
        "UI settings multipart accepted");
      Exchange (Direct ("POST", "/users/alice/admin/settings/account_lists/following",
        "multipart/form-data; boundary=xyz",
        "--xyz" & CRLF
        & "Content-Disposition: form-data; name=""list_csv""" & CRLF & CRLF
        & "value" & CRLF & "--xyz--" & CRLF), 200,
        "UI account-list multipart accepted");
      Exchange (Direct ("POST", "/alice/admin/user-setup/advanced/resettle/key",
        "multipart/form-data; boundary=xyz",
        "--xyz" & CRLF
        & "Content-Disposition: form-data; name=""key_json""" & CRLF & CRLF
        & "value" & CRLF & "--xyz--" & CRLF), 200,
        "UI resettle multipart accepted");
   exception
      when Error : others =>
         Check (False, "body limit exchange raised: "
                & Ada.Exceptions.Exception_Name (Error));
         begin
            Close_Socket (Sock);
         exception
            when others => null;
         end;
   end;

   Server_Task.Finish;
   Check (Body_Limit_Fixture.Count = 5,
          "only allowed uploads reached the handler:"
          & Natural'Image (Body_Limit_Fixture.Count) & " (expected 5)");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("http body limit selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_HTTP_Body_Limit_Selftest;
