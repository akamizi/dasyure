with Ada.Text_IO;
with Stabbypossum_HTTP_Service; use Stabbypossum_HTTP_Service;
with Client_Fixture_Handler;
procedure Client_Fixture is
   Remote, Gateway : Service;
   OK : Boolean;
begin
   Start (Remote, Client_Fixture_Handler.Target'Access,
          Address => "0.0.0.0", Port => 0, Success => OK, Max_Body_Bytes => 1024,
          Upload_Root => "");
   pragma Assert (OK);
   Client_Fixture_Handler.Configure (Bound_Port (Remote));
   Start (Gateway, Client_Fixture_Handler.Gateway'Access,
          Address => "127.0.0.1", Port => 0, Success => OK, Max_Body_Bytes => 1024,
          Upload_Root => "");
   pragma Assert (OK);
   Ada.Text_IO.Put_Line ("PORT=" & Natural'Image (Bound_Port (Gateway)));
   Ada.Text_IO.Flush;
   Wait (Gateway);
   Stop (Gateway);
   Stop (Remote);
end Client_Fixture;
