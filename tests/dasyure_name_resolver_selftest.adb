--  A name lookup that does not answer costs its caller the deadline, five
--  seconds, and no more: it comes back unresolved, and meanwhile another
--  name resolves at once on another resolver task.  With every resolver
--  task stuck, a lookup still returns at the deadline instead of queueing
--  for ever; once the stuck lookups end, their late answers are dropped
--  and lookups work again.  No network: the stuck resolver is a fault
--  hook that waits on a gate, and the good name is localhost.

with Ada.Command_Line;
with Ada.Real_Time;
with Ada.Text_IO;

with Dasyure_Name_Resolver;

procedure Dasyure_Name_Resolver_Selftest is
   use type Ada.Real_Time.Time;
   package Resolver renames Dasyure_Name_Resolver;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Seconds_Since (Start : Ada.Real_Time.Time) return Duration is
     (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Start));

   protected Gate is
      entry Wait;
      procedure Open;
   private
      Opened : Boolean := False;
   end Gate;

   protected body Gate is
      entry Wait when Opened is
      begin
         null;
      end Wait;

      procedure Open is
      begin
         Opened := True;
      end Open;
   end Gate;

   protected Spare_Gate is
      entry Wait;
      procedure Open;
   private
      Opened : Boolean := False;
   end Spare_Gate;

   protected body Spare_Gate is
      entry Wait when Opened is
      begin
         null;
      end Wait;

      procedure Open is
      begin
         Opened := True;
      end Open;
   end Spare_Gate;

   --  Counts the spare names that reached a resolver task, so the test
   --  waits for that and not for a guess of how long it takes.
   protected Spare_Count is
      procedure Add;
      function Value return Natural;
   private
      N : Natural := 0;
   end Spare_Count;

   protected body Spare_Count is
      procedure Add is
      begin
         N := N + 1;
      end Add;

      function Value return Natural is (N);
   end Spare_Count;

   --  A name that starts with "hang" is a resolver that does not answer
   --  until the gate opens; one that starts with "spare", until the
   --  spare gate does.
   procedure Hook (Host : String) is
   begin
      if Host'Length >= 4 and then Host (Host'First .. Host'First + 3) = "hang"
      then
         Gate.Wait;
      elsif Host'Length >= 5
        and then Host (Host'First .. Host'First + 4) = "spare"
      then
         Spare_Count.Add;
         Spare_Gate.Wait;
      end if;
   end Hook;

   Slack : constant Duration := 1.0;

   type Result is record
      Got   : Resolver.Answer;
      Spent : Duration := 0.0;
   end record;
   Hung : array (1 .. 10) of Result;

   task type Hanger is
      entry Start (Index : Positive);
   end Hanger;

   task body Hanger is
      Mine    : Positive;
      Started : Ada.Real_Time.Time;
   begin
      accept Start (Index : Positive) do
         Mine := Index;
      end Start;
      Started := Ada.Real_Time.Clock;
      Hung (Mine).Got := Resolver.Lookup
        ("hang-" & Positive'Image (Mine) (2 .. Positive'Image (Mine)'Last)
         & ".test");
      Hung (Mine).Spent := Seconds_Since (Started);
   end Hanger;

   Spare_Hung : array (1 .. Resolver.Spare_Max) of Result;

   task type Spare_Hanger is
      entry Start (Index : Positive);
   end Spare_Hanger;

   task body Spare_Hanger is
      Mine : Positive;
   begin
      accept Start (Index : Positive) do
         Mine := Index;
      end Start;
      Spare_Hung (Mine).Got := Resolver.Lookup
        ("spare-" & Positive'Image (Mine) (2 .. Positive'Image (Mine)'Last)
         & ".test", Spare => True);
   end Spare_Hanger;

   Started : Ada.Real_Time.Time;
   Got     : Resolver.Answer;
begin
   Got := Resolver.Lookup ("localhost");
   Check (Got.Count > 0 and then not Got.Timed_Out, "localhost resolves");

   Resolver.Before_Lookup := Hook'Unrestricted_Access;

   --  One stuck lookup; another name resolves meanwhile.
   declare
      First : Hanger;
   begin
      First.Start (1);
      delay 0.2;
      Started := Ada.Real_Time.Clock;
      Got := Resolver.Lookup ("localhost");
      Check (Got.Count > 0, "localhost resolves while a lookup hangs");
      Check (Seconds_Since (Started) < Slack,
             "localhost is not held by the hanging lookup:"
             & Duration'Image (Seconds_Since (Started)));
   end;
   Check (Hung (1).Got.Count = 0 and then Hung (1).Got.Timed_Out,
          "a hanging lookup comes back unresolved, timed out");
   Check (Hung (1).Spent >= Resolver.Deadline - 0.1
            and then Hung (1).Spent <= Resolver.Deadline + Slack,
          "a hanging lookup takes the deadline:"
          & Duration'Image (Hung (1).Spent));

   --  Every resolver task stuck: a lookup still returns at the deadline.
   declare
      Crowd : array (2 .. 10) of Hanger;
   begin
      for I in Crowd'Range loop
         Crowd (I).Start (I);
      end loop;
      delay 0.5;
      Started := Ada.Real_Time.Clock;
      Got := Resolver.Lookup ("localhost");
      Check (Got.Count = 0 and then Got.Timed_Out,
             "with every resolver stuck, a lookup is unresolved");
      Check (Seconds_Since (Started) <= Resolver.Deadline + Slack,
             "with every resolver stuck, a lookup returns at the deadline:"
             & Duration'Image (Seconds_Since (Started)));
   end;
   for I in 2 .. 10 loop
      Check (Hung (I).Got.Count = 0
               and then Hung (I).Spent <= Resolver.Deadline + Slack,
             "stuck lookup" & Positive'Image (I) & " returns at the deadline:"
             & Duration'Image (Hung (I).Spent));
   end loop;

   --  The stuck lookups end; their answers are dropped, their slots come
   --  back: more lookups than there are slots all resolve.
   Gate.Open;
   delay 0.2;
   for I in 1 .. 40 loop
      Got := Resolver.Lookup ("localhost");
      Check (Got.Count > 0 and then not Got.Timed_Out,
             "lookup" & Positive'Image (I) & " after the stuck ones ended");
      exit when Got.Count = 0;
   end loop;

   --  Best effort (audience): with Spare_Max names stuck, the next spare
   --  lookup waits for a place and comes back at the deadline -- also
   --  after its stuck ones were abandoned, as they still hold their
   --  tasks -- while an ordinary lookup resolves at once.  Once they end,
   --  spare lookups work.  Every wait is for a condition, bounded.
   declare
      Stuck : array (1 .. Resolver.Spare_Max) of Spare_Hanger;
      Until_Time : Ada.Real_Time.Time;
   begin
      for I in Stuck'Range loop
         Stuck (I).Start (I);
      end loop;
      Until_Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (30);
      while Spare_Count.Value < Resolver.Spare_Max
        and then Ada.Real_Time.Clock < Until_Time
      loop
         delay 0.05;
      end loop;
      Check (Spare_Count.Value = Resolver.Spare_Max,
             "the stuck spare names reached their resolver tasks");
      Started := Ada.Real_Time.Clock;
      Got := Resolver.Lookup ("localhost");
      Check (Got.Count > 0, "an ordinary lookup resolves beside stuck spares");
      Started := Ada.Real_Time.Clock;
      Got := Resolver.Lookup ("localhost", Spare => True);
      Check (Got.Timed_Out
               and then Seconds_Since (Started) >= Resolver.Deadline - 0.1,
             "a spare lookup past Spare_Max waits for a place, to the deadline");
   end;
   for I in Spare_Hung'Range loop
      Check (Spare_Hung (I).Got.Timed_Out,
             "stuck spare" & Positive'Image (I) & " times out");
   end loop;
   Got := Resolver.Lookup ("localhost", Spare => True);
   Check (Got.Timed_Out,
          "abandoned spares still stuck in libc keep their places");
   Spare_Gate.Open;
   declare
      Until_Time : constant Ada.Real_Time.Time :=
        Ada.Real_Time.Clock + Ada.Real_Time.Seconds (30);
   begin
      loop
         Got := Resolver.Lookup ("localhost", Spare => True);
         exit when Got.Count > 0 or else Ada.Real_Time.Clock >= Until_Time;
      end loop;
   end;
   Check (Got.Count > 0 and then not Got.Timed_Out,
          "a spare lookup resolves once the stuck ones ended");
   Resolver.Before_Lookup := null;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("PASS dasyure_name_resolver_selftest");
   else
      Ada.Text_IO.Put_Line
        ("FAILED dasyure_name_resolver_selftest:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Name_Resolver_Selftest;
