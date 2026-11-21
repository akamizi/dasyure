--  An outbound fetch's body buffer grows with the body, up to the cap:
--  a small answer takes a small buffer, an answer of exactly the cap
--  still arrives whole, and one byte over the cap is refused as
--  Response_Too_Large, as when the whole cap was taken before the first
--  byte.  A server on 127.0.0.1 in this process answers each request
--  with a body of the size the path names.

with Ada.Command_Line;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.Sockets;

with Native_HTTP_Client;

procedure Stabbypossum_HTTP_Growing_Selftest is
   use Ada.Strings.Unbounded;
   use GNAT.Sockets;
   use type Native_HTTP_Client.Result;
   use type Ada.Streams.Stream_Element_Offset;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   KiB : constant := 1_024;
   Cap : constant := 1_024 * KiB;

   Listener : Socket_Type;
   Bound    : Sock_Addr_Type;

   function Image (Value : Natural) return String is
     (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));

   --  Reads a request up to its blank line and answers with a body of
   --  the size in the path, "/<size>", every byte 'x'.
   task Server is
      entry Serve (Count : Positive);
   end Server;

   task body Server is
      Requests : Positive;
   begin
      accept Serve (Count : Positive) do
         Requests := Count;
      end Serve;
      for Unused in 1 .. Requests loop
         declare
            Client  : Socket_Type;
            Peer    : Sock_Addr_Type;
            Data    : Ada.Streams.Stream_Element_Array (1 .. 4_096);
            Last    : Ada.Streams.Stream_Element_Offset;
            Request : Unbounded_String;
         begin
            Accept_Socket (Listener, Client, Peer);
            loop
               Receive_Socket (Client, Data, Last);
               exit when Last < Data'First;
               for I in Data'First .. Last loop
                  Append (Request, Character'Val (Data (I)));
               end loop;
               exit when Index (Request, ASCII.CR & ASCII.LF & ASCII.CR & ASCII.LF) > 0;
            end loop;
            declare
               Text  : constant String := To_String (Request);
               Slash : constant Natural := Ada.Strings.Fixed.Index (Text, "/");
               Space : constant Natural :=
                 Ada.Strings.Fixed.Index (Text (Slash .. Text'Last), " ");
               Size  : constant Natural := Natural'Value (Text (Slash + 1 .. Space - 1));
               Head  : constant String :=
                 "HTTP/1.1 200 OK" & ASCII.CR & ASCII.LF
                 & "Content-Type: application/json" & ASCII.CR & ASCII.LF
                 & "Content-Length: " & Image (Size) & ASCII.CR & ASCII.LF
                 & "Connection: close" & ASCII.CR & ASCII.LF & ASCII.CR & ASCII.LF;
               Chunk : constant Ada.Streams.Stream_Element_Array (1 .. 4_096) :=
                 [others => Character'Pos ('x')];
               Left  : Natural := Size;

               procedure Send (Bytes : Ada.Streams.Stream_Element_Array) is
                  Sent : Ada.Streams.Stream_Element_Offset;
                  From : Ada.Streams.Stream_Element_Offset := Bytes'First;
               begin
                  while From <= Bytes'Last loop
                     Send_Socket (Client, Bytes (From .. Bytes'Last), Sent);
                     exit when Sent < From;
                     From := Sent + 1;
                  end loop;
               end Send;

               Header : Ada.Streams.Stream_Element_Array
                 (1 .. Ada.Streams.Stream_Element_Offset (Head'Length));
            begin
               for I in Head'Range loop
                  Header (Ada.Streams.Stream_Element_Offset (I - Head'First + 1)) :=
                    Character'Pos (Head (I));
               end loop;
               Send (Header);
               while Left > 0 loop
                  declare
                     Take : constant Natural := Natural'Min (Left, Chunk'Length);
                  begin
                     Send (Chunk (1 .. Ada.Streams.Stream_Element_Offset (Take)));
                     Left := Left - Take;
                  end;
               end loop;
            exception
               when others => null;  --  the client hung up on an oversize body
            end;
            Close_Socket (Client);
         exception
            when others => null;
         end;
      end loop;
   end Server;

   procedure Fetch
     (Size : Natural; Status : out Native_HTTP_Client.Result;
      Last, Allocated : out Natural; Answer : out Unbounded_String)
   is
      HTTP_Status : Natural;
   begin
      Native_HTTP_Client.Request_Growing
        ("fixture.invalid", "/" & Image (Size), False, [127, 0, 0, 1],
         [others => 0], Positive (Bound.Port), False, Native_HTTP_Client.Get,
         "", "", 20_000, Cap, Answer, Last, HTTP_Status, Status, Allocated,
         Allow_Test_Loopback => True);
   end Fetch;

   Status    : Native_HTTP_Client.Result;
   Last      : Natural;
   Allocated : Natural;
   Answer    : Unbounded_String;
begin
   Create_Socket (Listener);
   Set_Socket_Option (Listener, Socket_Level, (Reuse_Address, True));
   Bind_Socket (Listener, (Family_Inet, Inet_Addr ("127.0.0.1"), 0));
   Listen_Socket (Listener);
   Bound := Get_Socket_Name (Listener);
   Server.Serve (5);

   Fetch (100, Status, Last, Allocated, Answer);
   Check (Status = Native_HTTP_Client.OK and then Last = 100
          and then Length (Answer) = 100,
          "a small body arrives: " & Status'Image & Last'Image);
   Check (Allocated = 64 * KiB, "a small body takes 64 KiB:" & Allocated'Image);

   Fetch (200 * KiB, Status, Last, Allocated, Answer);
   Check (Status = Native_HTTP_Client.OK and then Last = 200 * KiB
          and then Length (Answer) = 200 * KiB,
          "a 200 KiB body arrives: " & Status'Image & Last'Image);
   Check (Allocated = 256 * KiB, "a 200 KiB body takes 256 KiB:" & Allocated'Image);

   Fetch (Cap, Status, Last, Allocated, Answer);
   Check (Status = Native_HTTP_Client.OK and then Last = Cap
          and then Length (Answer) = Cap
          and then Element (Answer, Cap) = 'x',
          "a body of exactly the cap arrives whole: " & Status'Image & Last'Image);
   Check (Allocated = Cap, "the cap is the most taken:" & Allocated'Image);

   Fetch (Cap + 1, Status, Last, Allocated, Answer);
   Check (Status = Native_HTTP_Client.Response_Too_Large and then Last = 0
          and then Length (Answer) = 0,
          "one byte over the cap is refused: " & Status'Image & Last'Image);

   Fetch (0, Status, Last, Allocated, Answer);
   Check (Status = Native_HTTP_Client.OK and then Last = 0
          and then Length (Answer) = 0 and then Allocated = 0,
          "an empty body takes nothing: " & Status'Image & Allocated'Image);

   Close_Socket (Listener);
   if Failures = 0 then
      Ada.Text_IO.Put_Line ("http growing selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_HTTP_Growing_Selftest;
