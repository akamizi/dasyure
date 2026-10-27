--  A batch of requests that do not depend on one another takes as long
--  as its slowest, not as long as all of them: twenty jobs of half a
--  second each end in about a second and a half, never more than eight
--  running at once.  One that fails leaves the others alone, and a batch
--  started inside a job of another batch ends too.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Text_IO;

with Stabbypossum_Fetch_Pool;

procedure Stabbypossum_Fetch_Pool_Selftest is
   use type Ada.Calendar.Time;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   protected Gauge is
      procedure Enter;
      procedure Leave;
      function Peak return Natural;
   private
      Now, Most : Natural := 0;
   end Gauge;

   protected body Gauge is
      procedure Enter is
      begin
         Now := Now + 1;
         Most := Natural'Max (Most, Now);
      end Enter;

      procedure Leave is
      begin
         Now := Now - 1;
      end Leave;

      function Peak return Natural is (Most);
   end Gauge;

   Done : array (1 .. 20) of Boolean := [others => False];

   procedure Slow (Index : Positive) is
   begin
      Gauge.Enter;
      delay 0.5;
      Done (Index) := True;
      Gauge.Leave;
      if Index = 7 then
         raise Constraint_Error with "job 7 fails on purpose";
      end if;
   end Slow;

   Inner_Done : array (1 .. 3) of Boolean := [others => False];

   procedure Inner (Index : Positive) is
   begin
      delay 0.1;
      Inner_Done (Index) := True;
   end Inner;

   Outer_Done : array (1 .. 4) of Boolean := [others => False];

   procedure Outer (Index : Positive) is
   begin
      if Index = 1 then
         Stabbypossum_Fetch_Pool.Run_All (Inner_Done'Length, Inner'Access);
      end if;
      Outer_Done (Index) := True;
   end Outer;

   Start : Ada.Calendar.Time := Ada.Calendar.Clock;
   Took  : Duration;
begin
   Stabbypossum_Fetch_Pool.Run_All (Done'Length, Slow'Access);
   Took := Ada.Calendar.Clock - Start;
   Check (Done = [Done'Range => True], "every job ran, the failing one too");
   Check (Took < 3.0, "in parallel, not one after the other:" & Took'Image);
   Check (Gauge.Peak <= Stabbypossum_Fetch_Pool.Max_Parallel,
          "never more than Max_Parallel at once:" & Gauge.Peak'Image);
   Check (Gauge.Peak > 1, "more than one at once:" & Gauge.Peak'Image);

   Start := Ada.Calendar.Clock;
   Stabbypossum_Fetch_Pool.Run_All (Outer_Done'Length, Outer'Access);
   Took := Ada.Calendar.Clock - Start;
   Check (Outer_Done = [Outer_Done'Range => True]
          and then Inner_Done = [Inner_Done'Range => True],
          "a batch inside a batch ends");
   Check (Took < 3.0, "the nested batch did not stall:" & Took'Image);

   Stabbypossum_Fetch_Pool.Run_All (0, Slow'Access);

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("fetch pool selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Fetch_Pool_Selftest;
