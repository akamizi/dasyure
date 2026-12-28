--  A host that timed out twice running is not waited on again: a request
--  to a peer that takes the connection and never answers waits for the
--  first byte, five seconds, and so does the one after it; the next one,
--  within the minute, fails at once with the same answer, a timeout.
--
--  One timeout alone holds nothing back, for a busy host has a slow moment
--  and every delivery signed there would be refused for a minute.  An
--  answer between two timeouts starts the count again, and requests that
--  were waiting together count as one: they met the same slow moment.
--
--  No network is needed: each peer is a socket on the loopback, silent or
--  answering as it is told, and each case has a peer of its own.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Text_IO;

with GNAT.Sockets;

with Dasyure_S2S_HTTP;

procedure Dasyure_Recent_Timeout_Selftest is
   use type Ada.Calendar.Time;

   protected Report is
      procedure Check (Condition : Boolean; Label : String);
      function Failed return Boolean;
   private
      Failures : Natural := 0;
   end Report;

   protected body Report is
      procedure Check (Condition : Boolean; Label : String) is
      begin
         if not Condition then
            Failures := Failures + 1;
            Ada.Text_IO.Put_Line ("FAIL: " & Label);
         end if;
      end Check;

      function Failed return Boolean is (Failures > 0);
   end Report;

   --  Takes every connection; answers it, or keeps it and says nothing.
   task type Peer is
      entry Start (Port : out GNAT.Sockets.Port_Type);
      entry Answer (On : Boolean);
      entry Stop;
   end Peer;

   task body Peer is
      use type GNAT.Sockets.Selector_Status;
      Reply : constant String :=
        "HTTP/1.1 200 OK" & ASCII.CR & ASCII.LF
        & "content-type: application/json" & ASCII.CR & ASCII.LF
        & "content-length: 2" & ASCII.CR & ASCII.LF
        & "connection: close" & ASCII.CR & ASCII.LF
        & ASCII.CR & ASCII.LF & "{}";
      Server    : GNAT.Sockets.Socket_Type;
      Address   : GNAT.Sockets.Sock_Addr_Type :=
        (Family => GNAT.Sockets.Family_Inet,
         Addr   => GNAT.Sockets.Inet_Addr ("127.0.0.1"),
         Port   => 0);
      Kept      : array (1 .. 16) of GNAT.Sockets.Socket_Type;
      Count     : Natural := 0;
      Answering : Boolean := False;
      Running   : Boolean := True;
   begin
      GNAT.Sockets.Create_Socket (Server);
      GNAT.Sockets.Bind_Socket (Server, Address);
      GNAT.Sockets.Listen_Socket (Server, 8);
      Address := GNAT.Sockets.Get_Socket_Name (Server);
      accept Start (Port : out GNAT.Sockets.Port_Type) do
         Port := Address.Port;
      end Start;
      while Running loop
         select
            accept Answer (On : Boolean) do
               Answering := On;
            end Answer;
         or
            accept Stop;
            Running := False;
         else
            declare
               Client : GNAT.Sockets.Socket_Type;
               From   : GNAT.Sockets.Sock_Addr_Type;
               Status : GNAT.Sockets.Selector_Status;
               Data   : Ada.Streams.Stream_Element_Array (1 .. 4_096);
               Last   : Ada.Streams.Stream_Element_Offset;
            begin
               GNAT.Sockets.Accept_Socket
                 (Server, Client, From, Timeout => 0.1, Status => Status);
               if Status = GNAT.Sockets.Completed then
                  if Answering then
                     GNAT.Sockets.Receive_Socket (Client, Data, Last);
                     String'Write (GNAT.Sockets.Stream (Client), Reply);
                     GNAT.Sockets.Close_Socket (Client);
                  else
                     Count := Count + 1;
                     Kept (Count) := Client;
                  end if;
               end if;
            end;
         end select;
      end loop;
      for I in 1 .. Count loop
         GNAT.Sockets.Close_Socket (Kept (I));
      end loop;
      GNAT.Sockets.Close_Socket (Server);
   exception
      when Error : others =>
         Report.Check
           (False, "peer: " & Ada.Exceptions.Exception_Information (Error));
   end Peer;

   function URL_Of (Port : GNAT.Sockets.Port_Type) return String is
      Image : constant String := Port'Image;
   begin
      return "http://127.0.0.1:" & Image (Image'First + 1 .. Image'Last)
        & "/peer";
   end URL_Of;

   type Expectation is (Waited, At_Once, Answered);

   procedure Get (URL, Label : String; Expected : Expectation) is
      Start  : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Result : constant Dasyure_S2S_HTTP.HTTP_Result :=
        Dasyure_S2S_HTTP.Plain_Get_JSON (URL);
      Took   : constant Duration := Ada.Calendar.Clock - Start;
   begin
      Report.Check
        (Result.Status = (if Expected = Answered then 200 else 599),
         Label & ": status" & Result.Status'Image);
      Report.Check
        ((if Expected = Waited then Took >= 4.0 and then Took < 12.0
          else Took < 1.0),
         Label & ": expected " & Expected'Image & ", took" & Took'Image);
   end Get;

begin
   Ada.Environment_Variables.Set ("DASYURE_ALLOW_LOOPBACK_OUTBOUND", "1");
   declare
      task Two_Running;
      task Answer_Between;
      task Waiting_Together;

      task body Two_Running is
         Silent : Peer;
         Port   : GNAT.Sockets.Port_Type;
      begin
         Silent.Start (Port);
         Get (URL_Of (Port), "two running, first", Waited);
         Get (URL_Of (Port), "two running, second", Waited);
         Get (URL_Of (Port), "two running, third", At_Once);
         Silent.Stop;
      end Two_Running;

      task body Answer_Between is
         Slow : Peer;
         Port : GNAT.Sockets.Port_Type;
      begin
         Slow.Start (Port);
         Get (URL_Of (Port), "answer between, first", Waited);
         Slow.Answer (True);
         Get (URL_Of (Port), "answer between, answered", Answered);
         Slow.Answer (False);
         Get (URL_Of (Port), "answer between, second", Waited);
         Slow.Answer (True);
         Get (URL_Of (Port), "answer between, still asked", Answered);
         Slow.Stop;
      end Answer_Between;

      task body Waiting_Together is
         Slow : Peer;
         Port : GNAT.Sockets.Port_Type;
      begin
         Slow.Start (Port);
         declare
            task Beside;
            task body Beside is
            begin
               Get (URL_Of (Port), "together, one", Waited);
            end Beside;
         begin
            Get (URL_Of (Port), "together, other", Waited);
         end;
         Slow.Answer (True);
         Get (URL_Of (Port), "together, then asked", Answered);
         Slow.Stop;
      end Waiting_Together;
   begin
      null;
   end;

   if Report.Failed then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("recent timeout selftest ok");
   end if;
end Dasyure_Recent_Timeout_Selftest;
