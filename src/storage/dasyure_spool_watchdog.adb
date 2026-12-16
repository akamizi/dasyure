with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Strings.Unbounded;

with Dasyure_Log;
with Dasyure_Spool_IO.V2;
with Dasyure_Spool_Journal;
with Dasyure_Spool_Queues;

package body Dasyure_Spool_Watchdog is
   package G renames Dasyure_Spool_Gauges;
   use type Ada.Real_Time.Time;
   use type G.Count;

   --  Written by the watchdog task alone, read by the selftest.
   Alert_Count : Natural := 0 with Atomic;
   Alerted     : G.Gauge := G.G_Journal with Atomic;

   function Alerts return Natural is (Alert_Count);
   function Last_Alert return G.Gauge is (Alerted);

   type Quiet_Row is array (G.Gauge) of Natural with Atomic_Components;
   Quiet : Quiet_Row := [others => 0];

   function Quiet_For (Which : G.Gauge) return Natural is (Quiet (Which));

   procedure Say_Gauges is
      package MQ renames Dasyure_Spool_Queues;
      package J renames Dasyure_Spool_Journal;
      package IO renames Dasyure_Spool_IO.V2;
      Extra : Ada.Strings.Unbounded.Unbounded_String;
   begin
      for State in MQ.Memory_State loop
         declare
            Name : constant String := MQ.Name (State);
         begin
            Ada.Strings.Unbounded.Append
              (Extra, Dasyure_Log.Field (Name, MQ.Places (State))
               & Dasyure_Log.Field
                 (Name & "-bytes", Natural (Long_Long_Integer'Min
                    (MQ.Bytes (State), Long_Long_Integer (Natural'Last)))));
         end;
      end loop;
      Dasyure_Log.Info_XULF
        (Context => "spool.memory",
         Event   => "gauges",
         Reason  => "periodic",
         File    => "src/storage/dasyure_spool_watchdog.adb",
         Line    => 1,
         Site    => "xulf-1d7e4a90-6b3c-4f25-8a1e-9c0b5d2f7e46",
         Extra   => Ada.Strings.Unbounded.To_String (Extra)
           & Dasyure_Log.Field ("journal-segments", J.Open_Segments)
           & Dasyure_Log.Field ("journal-pending", J.Pending_Lines)
           & Dasyure_Log.Field
             ("journal-lines", Natural (J.Lines_Written mod 2 ** 31))
           & Dasyure_Log.Field ("journal-fsync-ms", J.Last_Fsync_Ms)
           & Dasyure_Log.Field
             ("journal-waiters-max", IO.Journal_Waiters_Max)
           & Dasyure_Log.Field
             ("publish-tmp-full", IO.Publications (IO.Tmp_Full))
           & Dasyure_Log.Field
             ("publish-journal-unavailable",
              IO.Publications (IO.Journal_Unavailable))
           & Dasyure_Log.Field
             ("publish-handed-over", IO.Publications (IO.Handed_Over))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields => "retry");
   end Say_Gauges;

   task body Watchdog is
      type Seen_Row is array (G.Gauge) of G.Count;
      type Time_Row is array (G.Gauge) of Ada.Real_Time.Time;
      type Flag_Row is array (G.Gauge) of Boolean;
      Seen      : Seen_Row := [others => 0];
      Moved_At  : Time_Row := [others => Ada.Real_Time.Clock];
      Said_At   : Time_Row := [others => Ada.Real_Time.Time_First];
      Raised    : Flag_Row := [others => False];
      Next      : Ada.Real_Time.Time;
      Said_Gauges : Ada.Real_Time.Time := Ada.Real_Time.Clock;
   begin
      accept Start;
      Next := Ada.Real_Time.Clock;
      --  Counted from Start, when the spool is up: from the task's birth,
      --  a slow start-up (four minutes on a busy node) read as a stall.
      Moved_At := [others => Next];
      for Which in G.Gauge loop
         Seen (Which) := G.Progress (Which);
      end loop;
      loop
         Next := Next + Ada.Real_Time.To_Time_Span (Period);
         delay until Next;
         begin
            declare
               Now : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
            begin
               for Which in G.Gauge loop
                  declare
                     Progress : constant G.Count := G.Progress (Which);
                     Backlog  : constant Natural := G.Backlog (Which);
                     Without  : Duration;
                  begin
                     if Progress /= Seen (Which) or else Backlog = 0 then
                        if Raised (Which) and then Progress /= Seen (Which)
                        then
                           Dasyure_Log.Info_XULF
                             (Context => "spool.watchdog",
                              Event   => "state-recovered",
                              Reason  => "progress",
                              File    =>
                                "src/storage/dasyure_spool_watchdog.adb",
                              Line    => 1,
                              Site    =>
                                "xulf-3e9a1c57-0b4d-4f28-9c61-7d2e5a8b0f13",
                              Extra   =>
                                Dasyure_Log.Field ("state", G.Name (Which))
                                & Dasyure_Log.Field ("backlog", Backlog)
                                & Dasyure_Log.Field ("retry", "false"),
                              Required_Fields => "state,backlog,retry");
                        end if;
                        Seen (Which) := Progress;
                        Moved_At (Which) := Now;
                        Raised (Which) := False;
                        Quiet (Which) := 0;
                     else
                        Without := Ada.Real_Time.To_Duration
                          (Now - Moved_At (Which));
                        Quiet (Which) := Natural (Without);
                        if Stalled (Backlog, Without)
                          and then (Said_At (Which) = Ada.Real_Time.Time_First
                                    or else Ada.Real_Time.To_Duration
                                      (Now - Said_At (Which)) >= Stall_After)
                        then
                           Said_At (Which) := Now;
                           Raised (Which) := True;
                           Alerted := Which;
                           Alert_Count := Alert_Count + 1;
                           Dasyure_Log.Error_XULF
                             (Context => "spool.watchdog",
                              Event   => "state-stalled",
                              Reason  => "no-progress-with-backlog",
                              File    =>
                                "src/storage/dasyure_spool_watchdog.adb",
                              Line    => 1,
                              Site    =>
                                "xulf-8b2d6f40-5c1e-4a97-b3d8-1f6e0c9a2d75",
                              Extra   =>
                                Dasyure_Log.Field ("state", G.Name (Which))
                                & Dasyure_Log.Field
                                  ("operation",
                                   G.Operation_Name (G.Current (Which)))
                                & Dasyure_Log.Field ("backlog", Backlog)
                                & Dasyure_Log.Field
                                  ("seconds", Natural (Without))
                                & Dasyure_Log.Field ("retry", "true"),
                              Required_Fields =>
                                "state,operation,backlog,seconds,retry");
                        end if;
                     end if;
                  end;
               end loop;
               if Ada.Real_Time.To_Duration (Now - Said_Gauges)
                 >= Gauge_Line_Every
               then
                  Said_Gauges := Now;
                  Say_Gauges;
               end if;
            end;
         exception
            when Error : others =>
               Dasyure_Log.Error_XULF
                 (Context => "spool.watchdog",
                  Event   => "cycle-failed",
                  Reason  => "exception",
                  File    => "src/storage/dasyure_spool_watchdog.adb",
                  Line    => 1,
                  Site    => "xulf-5f0c3a81-9e2b-4d64-a7c1-2b8e6d4f9a03",
                  Extra   =>
                    Dasyure_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Dasyure_Log.Field ("retry", "true"),
                  Required_Fields => "exception,retry");
         end;
      end loop;
   end Watchdog;

end Dasyure_Spool_Watchdog;
