--  What each spool worker is doing, for the watchdog and the inbox's
--  admission limit.  One row per worker thread: the thread that owns a
--  row is the only one that writes it, and every cell is atomic, so a
--  reader takes no lock and waits for nobody.  Nothing here is the
--  spool's state: a row says how much the thread last saw waiting and
--  when it last moved a message, not which messages there are.

with Dasyure_Spool_Helpers;

package Dasyure_Spool_Gauges is

   --  The spool's worker folders, tmp .. stalled, plus the journal
   --  writer.  One writer per row.
   type Gauge is
     (G_Tmp, G_Tarpit, G_Rate, G_Ingress, G_Validation, G_Ready,
      G_Scheduling,
      G_Egress_0, G_Egress_1, G_Egress_2, G_Egress_3,
      G_Egress_4, G_Egress_5, G_Egress_6, G_Egress_7,
      G_Local,
      G_Audience_0, G_Audience_1, G_Audience_2, G_Audience_3,
      G_Deferred_0, G_Deferred_1, G_Deferred_2, G_Deferred_3,
      G_Deferred_4, G_Deferred_5, G_Deferred_6, G_Deferred_7,
      G_Stalled,
      G_Journal);

   function Of_State
     (State : Dasyure_Spool_Helpers.V2_Worker_Folder) return Gauge
   is (Gauge'Val (Dasyure_Spool_Helpers.V2_Worker_Folder'Pos (State)));

   function Name (Which : Gauge) return String;

   --  What the thread is doing now; the watchdog names it.
   type Operation is
     (Op_Starting,
      Op_Waiting_For_Work,
      Op_Listing,
      Op_Reading,
      Op_Working,
      Op_Moving,
      Op_Target_Full,
      Op_Journal_Handoff,
      Op_Journal_Durable,
      Op_Unlinking_Source,
      Op_Staging,
      Op_Migrating_Legacy,
      Op_Journal_Write,
      Op_Journal_Fsync,
      Op_Journal_Rotate,
      Op_Retrying_After_Error);

   function Operation_Name (Op : Operation) return String;

   type Count is mod 2 ** 32;

   --  Writers: the thread that owns Which, and only it.
   procedure Set_Backlog (Which : Gauge; Value : Natural);
   procedure Advance (Which : Gauge);
   procedure Doing (Which : Gauge; Op : Operation);

   --  Readers: anybody.
   function Backlog (Which : Gauge) return Natural;
   function Progress (Which : Gauge) return Count;
   function Current (Which : Gauge) return Operation;

private

   type Backlog_Row is array (Gauge) of Natural
     with Atomic_Components;
   type Progress_Row is array (Gauge) of Count
     with Atomic_Components;
   type Operation_Row is array (Gauge) of Operation
     with Atomic_Components;

   --  Each cell has one writer, its gauge's thread; readers see a whole
   --  value, old or new, never a torn one.
   Backlogs   : Backlog_Row := [others => 0];
   Progresses : Progress_Row := [others => 0];
   Operations : Operation_Row := [others => Op_Starting];

end Dasyure_Spool_Gauges;
