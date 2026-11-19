--  A folder's thread with nothing to do sleeps until a file is put in
--  its folder, and a timed folder's until the next hour it holds.
--
--  No wake is lost: a file that lands after the thread looked at its
--  folder and before it waits wakes it at once, and so does every file
--  of a producer racing the thread.  A timed folder knows the next hour
--  it holds and sleeps no longer than that, nor longer than a minute.
--
--  Runs against an empty directory given as the only argument.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_JSON;
with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_Validator;
with Stabbypossum_Spool_Wakeup;

procedure Stabbypossum_Spool_V2_Wakeup_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;
   package Q renames Stabbypossum_Spool_Helpers;
   package Session_Of renames Stabbypossum_Sanitizer_Session;
   package Wakeup renames Stabbypossum_Spool_Wakeup;

   use type Ada.Calendar.Time;
   use type Durable.Open_Status;
   use type Durable.Publication_Status;
   use type Session_Of.Cycle_Status;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Generation : constant String := "1788361234567807-000";
   Failures : Natural := 0;

   procedure Check (OK : Boolean; Name : String) is
   begin
      if OK then
         Ada.Text_IO.Put_Line ("ok   " & Name);
      else
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failures := Failures + 1;
      end if;
   end Check;

   --  One control into tmp, as the server publishes one: tmp's gate is
   --  signalled.
   function Publish (Due_Us : Q.V2_Timestamp) return Boolean is
      Queue : Durable.Queue_Handle;
      Opened : Durable.Open_Status;
      Published : Durable.Publication_Status;
      ID : Unbounded_String;
   begin
      Durable.Open_Queue
        (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
         Generation, Durable.Current_Unix_Microseconds, Queue, Opened);
      if Opened /= Durable.Queue_Ready then
         return False;
      end if;
      Durable.Publish_Canonical
        (Queue         => Queue,
         Kind          => Stabbypossum_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job,
         Principal_UID => "",
         Data          => Stabbypossum_JSON.Create_Object,
         Logical_ID    => "",
         Due_Us        => Due_Us,
         Queue_ID      => ID,
         Status        => Published);
      return Published = Durable.Published;
   end Publish;

   Config : Stabbypossum_Server_Config.Server_Config;
   Session : Session_Of.Session;
   Cycle : Session_Of.Cycle_Status;
   Validated : Stabbypossum_Spool_Validator.Validator_Result;
   Started : Ada.Calendar.Time;
   Now : Q.V2_Timestamp;
begin
   if Base = "" then
      Ada.Text_IO.Put_Line ("usage: wakeup_selftest <empty-dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Config.Basedir := To_Unbounded_String (Base);
   Session_Of.Open (Session, Base, Generation);

   --  How long a timed folder sleeps.
   Now := Durable.Current_Unix_Microseconds;
   Check (Wakeup.Until_Due (0, Now) = Wakeup.Rescan
          and then Wakeup.Until_Due (Now + 120_000_000, Now) = Wakeup.Rescan
          and then Wakeup.Until_Due (Now - 1, Now) = 0.0
          and then Wakeup.Until_Due (Now + 2_500_000, Now) = 2.5,
          "a timed folder sleeps until its next hour, a minute at most");
   Check (Wakeup.Rescan = 60.0, "an idle folder is looked at once a minute");

   --  The thread looks at tmp and finds nothing; a control lands; then
   --  the thread waits, for as long as a minute, and is up at once.
   Session_Of.Route_One (Session, Config, Durable.Current_Unix_Microseconds, Cycle);
   Check (Cycle = Session_Of.Sanitizer_Idle, "tmp is empty");
   Check (Publish (Durable.Current_Unix_Microseconds), "a control published");
   Started := Ada.Calendar.Clock;
   Wakeup.Wait (Q.V2_Tmp, Wakeup.Rescan);
   Check (Ada.Calendar.Clock - Started < 1.0,
          "a file landing between the look and the wait wakes the thread");
   Session_Of.Route_One (Session, Config, Durable.Current_Unix_Microseconds, Cycle);
   Check (Cycle = Session_Of.Sanitizer_Processed, "and the next look finds it");
   Started := Ada.Calendar.Clock;
   Wakeup.Wait (Q.V2_Tmp, 0.3);
   Check (Ada.Calendar.Clock - Started >= 0.3,
          "a wake is spent once: the next wait sleeps");

   --  A producer races the thread: every control it puts in tmp is
   --  found within moments, though each wait could last a minute.
   declare
      Count : constant := 40;
      Routed : Natural := 0;
      Producer_OK : Boolean := True with Atomic;

      task Producer;
      task body Producer is
         Seed : Natural := 7;
      begin
         for I in 1 .. Count loop
            Seed := (Seed * 1103 + 12345) mod 997;
            delay Duration (Seed mod 20) / 1000.0;
            Producer_OK := Producer_OK
              and then Publish (Durable.Current_Unix_Microseconds);
         end loop;
      exception
         when others =>
            Producer_OK := False;
      end Producer;
   begin
      Started := Ada.Calendar.Clock;
      while Routed < Count
        and then Ada.Calendar.Clock - Started < 2.0 * Wakeup.Rescan
      loop
         Session_Of.Route_One
           (Session, Config, Durable.Current_Unix_Microseconds, Cycle);
         if Cycle = Session_Of.Sanitizer_Processed then
            Routed := Routed + 1;
         elsif Cycle = Session_Of.Sanitizer_Idle then
            Wakeup.Wait (Q.V2_Tmp, Wakeup.Rescan);
         else
            exit;
         end if;
      end loop;
      Check (Routed = Count and then Ada.Calendar.Clock - Started < 15.0,
             "no wake is lost to a producer racing the thread");
      Check (Producer_OK, "the producer published every control");
   end;

   --  A control due in a few seconds goes to scheduling, a timed folder:
   --  its thread finds nothing due, knows the hour, and sleeps until then.
   Now := Durable.Current_Unix_Microseconds;
   declare
      Due : constant Q.V2_Timestamp := Now + 5_000_000;
      Next : Q.V2_Timestamp;
   begin
      Check (Publish (Due), "a control due in five seconds published");
      --  Through tmp and validation, with the controls of the race.
      loop
         Session_Of.Route_One (Session, Config, Now, Cycle);
         exit when Cycle /= Session_Of.Sanitizer_Processed;
      end loop;
      loop
         Session_Of.Validate_One (Session, Config, Now, Cycle, Validated);
         exit when Cycle /= Session_Of.Sanitizer_Processed;
      end loop;
      Session_Of.Promote_One
        (Session, Q.V2_Scheduling, Q.V2_Ready, Q.V2_Schedule_Due, Now, Cycle);
      Next := Session_Of.Next_Due (Session);
      Check (Cycle = Session_Of.Sanitizer_Idle, "nothing in scheduling is due");
      Check (Next > Now and then Next <= Due,
             "scheduling knows the next hour it holds");
      Check (Wakeup.Until_Due (Next, Now) <= 5.0
             and then Wakeup.Until_Due (Next, Now) > 0.0,
             "and sleeps no longer than until then");
      Session_Of.Promote_One
        (Session, Q.V2_Scheduling, Q.V2_Ready, Q.V2_Schedule_Due, Due, Cycle);
      Check (Cycle = Session_Of.Sanitizer_Processed, "at its hour it moves on");
      Session_Of.Promote_One
        (Session, Q.V2_Scheduling, Q.V2_Ready, Q.V2_Schedule_Due, Due, Cycle);
      Check (Session_Of.Next_Due (Session) = 0,
             "an empty timed folder knows no hour, and sleeps a minute");
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("wakeup self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("wakeup self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Spool_V2_Wakeup_Selftest;
