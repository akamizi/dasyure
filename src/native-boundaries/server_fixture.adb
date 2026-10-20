with Ada.Command_Line;
with Ada.Real_Time; use Ada.Real_Time;
with Ada.Text_IO;
with Stabbypossum_HTTP_Service; use Stabbypossum_HTTP_Service;
with Server_Fixture_Handler;
procedure Server_Fixture is
   Item : Service;
   OK : Boolean;
   Seconds : constant Natural :=
     (if Ada.Command_Line.Argument_Count >= 1
      then Natural'Value (Ada.Command_Line.Argument (1)) else 30);
   Deadline : constant Time := Clock + To_Time_Span (Duration (Seconds));
begin
   Start (Item, Server_Fixture_Handler.Process'Access,
     Address => "0.0.0.0", Port => 0, Success => OK, Max_Body_Bytes => 1024,
     Upload_Root => (if Ada.Command_Line.Argument_Count >= 2
                    then Ada.Command_Line.Argument (2) else ""));
   pragma Assert (OK);
   Ada.Text_IO.Put_Line ("PORT=" & Natural'Image (Bound_Port (Item)));
   Ada.Text_IO.Flush;
   if Seconds = 0 then
      Wait (Item);
   else
      while Clock < Deadline loop
         pragma Assert (Healthy (Item));
         delay 0.01;
      end loop;
   end if;
   Stop (Item);
end Server_Fixture;
