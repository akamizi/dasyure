--  A host that timed out a moment ago is not waited on again: the first
--  request to a peer that takes the connection and never answers waits
--  for the first byte, five seconds; the next one, within the minute,
--  fails at once with the same answer, a timeout.  No network is needed:
--  the peer is a socket on the loopback that listens and never accepts,
--  so the kernel completes the handshake and nobody ever writes.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Environment_Variables;
with Ada.Text_IO;

with GNAT.Sockets;

with Stabbypossum_S2S_HTTP;

procedure Stabbypossum_Recent_Timeout_Selftest is
   use type Ada.Calendar.Time;
   use type GNAT.Sockets.Port_Type;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Silent  : GNAT.Sockets.Socket_Type;
   Address : GNAT.Sockets.Sock_Addr_Type :=
     (Family => GNAT.Sockets.Family_Inet,
      Addr   => GNAT.Sockets.Inet_Addr ("127.0.0.1"),
      Port   => 0);
begin
   Ada.Environment_Variables.Set ("STABBYPOSSUM_ALLOW_LOOPBACK_OUTBOUND", "1");
   GNAT.Sockets.Create_Socket (Silent);
   GNAT.Sockets.Bind_Socket (Silent, Address);
   GNAT.Sockets.Listen_Socket (Silent, 8);
   Address := GNAT.Sockets.Get_Socket_Name (Silent);

   declare
      URL : constant String :=
        "http://127.0.0.1:"
        & GNAT.Sockets.Port_Type'Image (Address.Port)
            (2 .. GNAT.Sockets.Port_Type'Image (Address.Port)'Last)
        & "/silent";
      Start  : Ada.Calendar.Time := Ada.Calendar.Clock;
      Result : Stabbypossum_S2S_HTTP.HTTP_Result :=
        Stabbypossum_S2S_HTTP.Plain_Get_JSON (URL);
      First  : constant Duration := Ada.Calendar.Clock - Start;
   begin
      Check (Result.Status = 599, "first: a timeout," & Result.Status'Image);
      Check (First >= 4.0 and then First < 12.0,
             "first: waited for the first byte," & First'Image);

      Start := Ada.Calendar.Clock;
      Result := Stabbypossum_S2S_HTTP.Plain_Get_JSON (URL);
      declare
         Second : constant Duration := Ada.Calendar.Clock - Start;
      begin
         Check (Result.Status = 599, "second: a timeout too," & Result.Status'Image);
         Check (Second < 1.0, "second: not waited on," & Second'Image);
      end;
   end;
   GNAT.Sockets.Close_Socket (Silent);

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("recent timeout selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Recent_Timeout_Selftest;
