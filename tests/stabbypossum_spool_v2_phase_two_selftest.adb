with Ada.Command_Line;
with Ada.Text_IO;

with Stabbypossum_Spool_IO.V2;

procedure Stabbypossum_Spool_V2_Phase_Two_Selftest is
begin
   if Ada.Command_Line.Argument_Count /= 1
     or else not Stabbypossum_Spool_IO.V2.Run_Phase_Two_Selftest
       (Ada.Command_Line.Argument (1))
   then
      Ada.Text_IO.Put_Line ("spool v2 phase-two self-test failed");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("spool v2 phase-two self-test ok");
   end if;
end Stabbypossum_Spool_V2_Phase_Two_Selftest;
