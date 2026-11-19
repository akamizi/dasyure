--  A purge job only asks: Request_Purge returns at once, asks made
--  before the runner takes them are one purge, and the runner takes the
--  ask and runs the purge beside the spool.
--
--  Runs against an empty directory given as the only argument.

with Ada.Command_Line;
with Ada.Real_Time; use Ada.Real_Time;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_Maintenance;
with Stabbypossum_Server_Config;

procedure Stabbypossum_Maintenance_Selftest is
   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Failures : Natural := 0;

   procedure Check (OK : Boolean; Name : String) is
   begin
      Ada.Text_IO.Put_Line ((if OK then "ok   " else "FAIL ") & Name);
      if not OK then
         Failures := Failures + 1;
      end if;
   end Check;

   Config : Stabbypossum_Server_Config.Server_Config;
   Began : Time;
begin
   if Base = "" then
      Ada.Text_IO.Put_Line ("usage: maintenance_selftest <empty-dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Config.Basedir := To_Unbounded_String (Base);
   Began := Clock;
   for I in 1 .. 3 loop
      Stabbypossum_Maintenance.Request_Purge (Config);
   end loop;
   Check (To_Duration (Clock - Began) < 1.0,
          "three asks return at once, no purge run by the caller");
   Check (Stabbypossum_Maintenance.Purge_Pending, "the ask is pending");
   declare
      Runner : Stabbypossum_Maintenance.Runner;
      Deadline : constant Time := Clock + Seconds (30);
   begin
      while Stabbypossum_Maintenance.Purge_Pending and then Clock < Deadline loop
         delay 0.1;
      end loop;
      Check (not Stabbypossum_Maintenance.Purge_Pending,
             "the runner took the ask and ran the purge");
      abort Runner;
   end;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("maintenance selftest: all passed");
   end if;
end Stabbypossum_Maintenance_Selftest;
