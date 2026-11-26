with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Hash;
with Ada.Task_Attributes;
with GNAT.Source_Info;
with Interfaces;

with Stabbypossum_Delivery_Receipts;
with Stabbypossum_JSON;

with Stabbypossum_FS;
with Stabbypossum_Log;
with Stabbypossum_FS_Helpers;
with Stabbypossum_FS_Test_Hooks;
with Stabbypossum_Sanitization_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Wakeup;
with Stabbypossum_Spool_Gauges;
with Stabbypossum_Spool_Journal;
with Stabbypossum_Spool_Memory_Helpers;
with Stabbypossum_Spool_Queues;
with Stabbypossum_Fault_Hang;

package body Stabbypossum_Spool_IO.V2 is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Ada.Containers.Count_Type;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_FS.Bounded_Read_Status;
   use type Stabbypossum_FS.Path_Probe_Status;
   use type Stabbypossum_Spool_Helpers.V2_Logical_Decision;
   use type Stabbypossum_Spool_Helpers.V2_Logical_Presence;
   use type Stabbypossum_FS_Helpers.Filesystem_Entry_Kind;
   use type Stabbypossum_FS.Mutation_Status;
   use type Stabbypossum_FS_Test_Hooks.Fault_Point;
   use type Stabbypossum_Spool_Envelope.V2.Envelope_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Form;
   use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
   use type Stabbypossum_Spool_Helpers.V2_Spool_State;
   use type Stabbypossum_Spool_Helpers.V2_State_Shape;
   use type Stabbypossum_Spool_Helpers.V2_Logical_Presence;

   function Join (Left, Right : String) return String is
   begin
      --  State names may carry one subdirectory ("stage/pre");
      --  Compose accepts only simple names, so join one level at a time.
      for Index in Right'Range loop
         if Right (Index) = '/' then
            return Join
              (Ada.Directories.Compose
                 (Left, Right (Right'First .. Index - 1)),
               Right (Index + 1 .. Right'Last));
         end if;
      end loop;
      return Ada.Directories.Compose (Left, Right);
   end Join;

   function State_Name (State : V2_State) return String is
   begin
      return Stabbypossum_Spool_Helpers.V2_State_Directory_Name (State);
   end State_Name;

   ------------------------------------------------------------------------
   --  The memory states (doc/spool-memory.md).
   --
   --  ingress, validation, ready and local are queues in memory once
   --  Start_Memory has run; every move into, inside or out of them is one
   --  queue move and one line of the journal, made by the one thread that
   --  holds the message:
   --
   --    folder -> memory   the folder's worker: takes a place in the
   --                       target, writes Enter (with the content and the
   --                       source file's name) and waits until it is on
   --                       the disk, removes the source file, queues it;
   --    memory -> memory   the source's worker: takes a place in the
   --                       target, hands Move, queues it, gives back its
   --                       place in the source;
   --    memory -> folder   the source's worker: writes the content as a
   --                       staging file, writes Gone (naming the staging
   --                       file and the target file) and waits until it
   --                       is on the disk, renames the staging file into
   --                       the folder, hands Done, gives back its place;
   --    memory -> final    delivered keeps no file: End, place given back.
   --
   --  So a stop at any instant leaves one answer: a message whose last
   --  line is Enter is in memory, and its source file, if still there,
   --  goes; one whose last line is Gone is in its folder, and its staging
   --  file, if still there, is renamed in; a staging file no Gone line
   --  names was never promised and goes.  Start_Memory settles exactly
   --  these, before any worker runs.

   package Memory_Queues renames Stabbypossum_Spool_Queues;
   package Journal renames Stabbypossum_Spool_Journal;
   package Memory_Rule renames Stabbypossum_Spool_Memory_Helpers;
   package Gauges renames Stabbypossum_Spool_Gauges;
   use type Memory_Rule.Where_Kind;
   use type V2_Reason;
   use type Journal.Outcome;

   --  Written once by Start_Memory, before the writer and every worker
   --  start, and only read after.
   Active : Boolean := False with Atomic;
   Memory_Base : Unbounded_String;
   Memory_Generation : Unbounded_String;

   --  Said once by the server before HTTP starts, read only after.
   Server_Mode : Boolean := False with Atomic;

   procedure Set_Server_Mode is
   begin
      Server_Mode := True;
   end Set_Server_Mode;

   function In_Server_Mode return Boolean is (Server_Mode);

   --  Each HTTP task says it is one as it starts: a publication then
   --  knows whose budget it runs on.  Task-local, shared with nobody.
   package HTTP_Task is new Ada.Task_Attributes (Boolean, False);

   procedure Set_HTTP_Task is
   begin
      HTTP_Task.Set_Value (True);
   end Set_HTTP_Task;


   --  The HTTP tasks waiting on the journal now, at most
   --  Max_HTTP_Journal_Waiters: taken without waiting, given back when
   --  the wait ends.  No I/O inside.
   --  Publications turned away or handed over since the start, by kind:
   --  written only inside Publication_Book's own operations.
   type Event_Totals is array (Publication_Event) of Natural
     with Atomic_Components;
   Publication_Totals : Event_Totals := [others => 0];

   Journal_Waiters_Cell : Natural := 0 with Atomic;
   Journal_Waiters_Max_Cell : Natural := 0 with Atomic;

   protected Journal_Waiters is
      procedure Try_Take (Granted : out Boolean);
      procedure Give_Back;
   private
      Count : Natural := 0;
   end Journal_Waiters;

   protected body Journal_Waiters is
      procedure Try_Take (Granted : out Boolean) is
      begin
         Granted := Count < Max_HTTP_Journal_Waiters;
         if Granted then
            Count := Count + 1;
            Journal_Waiters_Cell := Count;
            if Count > Journal_Waiters_Max_Cell then
               Journal_Waiters_Max_Cell := Count;
            end if;
         end if;
      end Try_Take;

      procedure Give_Back is
      begin
         if Count > 0 then
            Count := Count - 1;
         end if;
         Journal_Waiters_Cell := Count;
      end Give_Back;
   end Journal_Waiters;

   function Journal_Waiters_Now return Natural is (Journal_Waiters_Cell);
   function Journal_Waiters_Max return Natural is (Journal_Waiters_Max_Cell);

   --  The HTTP budgets (doc/spool-memory.md, "Why 2 s, 1 s and 4"), and
   --  an internal producer's.
   HTTP_Stuck_After   : constant Duration := 1.0;
   HTTP_Hand_Off_Wait : constant Duration := 0.5;
   HTTP_Budget        : constant Duration := 2.0;
   Internal_Budget    : constant Duration := 30.0;
   Settle_Slice       : constant Duration := 0.25;

   --  One bounded wait at a time; every one that runs out is said.
   Hand_Off_Wait : constant Duration := 5.0;
   Durable_Wait  : constant Duration := 5.0;
   Place_Wait    : constant Duration := 1.0;

   function Is_Memory_State (State : V2_State) return Boolean is
     (Memory_Rule.Is_Memory (State));

   function Memory_Active return Boolean is (Active);

   function Uses_Memory (State : V2_State) return Boolean is
     (Active and then Memory_Rule.Is_Memory (State));

   function Memory_Of (State : V2_State) return Memory_Queues.Memory_State is
     (case State is
        when Stabbypossum_Spool_Helpers.V2_Tmp => Memory_Queues.Tmp,
        when Stabbypossum_Spool_Helpers.V2_Ingress => Memory_Queues.Ingress,
        when Stabbypossum_Spool_Helpers.V2_Validation =>
          Memory_Queues.Validation,
        when Stabbypossum_Spool_Helpers.V2_Ready => Memory_Queues.Ready,
        when Stabbypossum_Spool_Helpers.V2_Egress_State =>
          Memory_Queues.Memory_State'Val
            (Memory_Queues.Memory_State'Pos (Memory_Queues.Egress_0)
             + Natural (Stabbypossum_Spool_Helpers.V2_Lane_Of (State))),
        when others => Memory_Queues.Local);

   function Is_Lane (State : V2_State) return Boolean is
     (State in Stabbypossum_Spool_Helpers.V2_Egress_State);

   procedure Apply_Test_Caps is
   begin
      for State in V2_State loop
         if Memory_Rule.Is_Memory (State) then
            declare
               Cap : constant Natural :=
                 Stabbypossum_Fault_Hang.Cap_Of (State_Name (State));
            begin
               if Cap > 0 then
                  Memory_Queues.Set_Test_Cap (Memory_Of (State), Cap);
                  Stabbypossum_Log.Warn_XULF
                    (Context => "spool.memory", Event => "test-cap",
                     Reason => "test-environment",
                     File => "src/storage/stabbypossum_spool_io-v2.adb",
                     Line => 27,
                     Site => "xulf-4c0e7b28-9d15-4a63-8f2b-3e6a1d9c5f07",
                     Extra => Stabbypossum_Log.Field ("state", State_Name (State))
                       & Stabbypossum_Log.Field ("places", Cap)
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields => "state,places,retry");
               end if;
            end;
         end if;
      end loop;
   end Apply_Test_Caps;

   function Gauge_Of (State : V2_State) return Gauges.Gauge is
     (if State in V2_Worker_Folder then Gauges.Of_State (State)
      else Gauges.G_Journal);

   function Partition_Matches_Envelope
     (Partition : Partition_Handle;
      Envelope  : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope)
      return Boolean
   is
      Kind : constant Stabbypossum_Spool_Helpers.V2_Partition_Kind :=
        Stabbypossum_Spool_Helpers.Parse_V2_Partition
          (To_String (Partition.Name));
      Scope : constant Stabbypossum_Spool_Envelope_Helpers.Queue_Scope :=
        Stabbypossum_Spool_Envelope.V2.Scope (Envelope);
      Job_Kind : constant Stabbypossum_Spool_Envelope_Helpers.Job_Kind :=
        Stabbypossum_Spool_Envelope.V2.Kind (Envelope);
      Data : constant Stabbypossum_JSON.Value :=
        Stabbypossum_Spool_Envelope.V2.Data (Envelope);

      function Timeline_Is (Expected : String) return Boolean is
      begin
         return Stabbypossum_JSON.Kind (Data) = Stabbypossum_JSON.Object_Value
           and then Stabbypossum_JSON.Has_Field (Data, "timeline")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "timeline")) =
             Stabbypossum_JSON.String_Value
           and then String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (Data, "timeline"))) = Expected;
      exception
         when Storage_Error =>
            raise;
         when others =>
            return False;
      end Timeline_Is;
   begin
      case Kind is
         when Stabbypossum_Spool_Helpers.V2_Global_Work_Partition =>
            return Scope = Stabbypossum_Spool_Envelope_Helpers.Global_Scope
              and then Job_Kind /=
                Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job;
         when Stabbypossum_Spool_Helpers.V2_User_Work_Partition =>
            return Scope = Stabbypossum_Spool_Envelope_Helpers.User_Scope
              and then Job_Kind /=
                Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job
              and then Stabbypossum_Spool_Envelope.V2.UID (Envelope) =
                Stabbypossum_Spool_Helpers.V2_Partition_UID
                  (To_String (Partition.Name));
         when Stabbypossum_Spool_Helpers.V2_Local_Federated_Partition =>
            return Scope = Stabbypossum_Spool_Envelope_Helpers.Global_Scope
              and then Stabbypossum_Spool_Envelope.V2.UID (Envelope) = ""
              and then Job_Kind =
                Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job
              and then Timeline_Is ("federated");
         when Stabbypossum_Spool_Helpers.V2_Local_Home_Partition =>
            return Scope = Stabbypossum_Spool_Envelope_Helpers.User_Scope
              and then Stabbypossum_Spool_Envelope.V2.UID (Envelope) =
                Stabbypossum_Spool_Helpers.V2_Partition_UID
                  (To_String (Partition.Name))
              and then Job_Kind =
                Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job
              and then Timeline_Is ("home");
         when Stabbypossum_Spool_Helpers.V2_Local_Notifications_Partition =>
            return Scope = Stabbypossum_Spool_Envelope_Helpers.User_Scope
              and then Stabbypossum_Spool_Envelope.V2.UID (Envelope) =
                Stabbypossum_Spool_Helpers.V2_Partition_UID
                  (To_String (Partition.Name))
              and then Job_Kind =
                Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job
              and then Timeline_Is ("notifications");
         when Stabbypossum_Spool_Helpers.V2_Local_Groups_Partition =>
            return Scope = Stabbypossum_Spool_Envelope_Helpers.User_Scope
              and then Stabbypossum_Spool_Envelope.V2.UID (Envelope) =
                Stabbypossum_Spool_Helpers.V2_Partition_UID
                  (To_String (Partition.Name))
              and then Job_Kind =
                Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job
              and then Timeline_Is ("groups");
         when Stabbypossum_Spool_Helpers.V2_Local_Authored_Partition =>
            return Scope = Stabbypossum_Spool_Envelope_Helpers.User_Scope
              and then Stabbypossum_Spool_Envelope.V2.UID (Envelope) =
                Stabbypossum_Spool_Helpers.V2_Partition_UID
                  (To_String (Partition.Name))
              and then Job_Kind =
                Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job
              and then Timeline_Is ("authored");
         when Stabbypossum_Spool_Helpers.V2_Invalid_Partition =>
            return False;
      end case;
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Partition_Matches_Envelope;

   function Timestamp_Image
     (Value : Stabbypossum_Spool_Helpers.V2_Timestamp) return String
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (1970, 1, 1, 0.0, Time_Zone => 0);
      Date : constant Ada.Calendar.Time :=
        Epoch + Duration (Value / 1_000_000);
      Image : constant String := Ada.Calendar.Formatting.Image
        (Date, Include_Time_Fraction => False, Time_Zone => 0);
   begin
      return Image;
   end Timestamp_Image;

   function Minute_Bucket
     (Value : Stabbypossum_Spool_Helpers.V2_Timestamp) return String
   is
      Image : constant String := Timestamp_Image (Value);
   begin
      return Image (Image'First .. Image'First + 3)
        & Image (Image'First + 5 .. Image'First + 6)
        & Image (Image'First + 8 .. Image'First + 9)
        & "T"
        & Image (Image'First + 11 .. Image'First + 12)
        & Image (Image'First + 14 .. Image'First + 15)
        & "Z";
   end Minute_Bucket;

   --  The first microsecond of a minute bucket, "YYYYMMDDTHHMMZ"; 0 for a
   --  name that is not one.
   function Minute_Bucket_Start
     (Name : String) return Stabbypossum_Spool_Helpers.V2_Timestamp
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0);
   begin
      if Name'Length /= 14 then
         return 0;
      end if;
      declare
         N : constant String (1 .. 14) := Name;
         Start : constant Ada.Calendar.Time :=
           Ada.Calendar.Formatting.Time_Of
             (Year      => Ada.Calendar.Year_Number'Value (N (1 .. 4)),
              Month     => Ada.Calendar.Month_Number'Value (N (5 .. 6)),
              Day       => Ada.Calendar.Day_Number'Value (N (7 .. 8)),
              Hour      => Ada.Calendar.Formatting.Hour_Number'Value (N (10 .. 11)),
              Minute    => Ada.Calendar.Formatting.Minute_Number'Value (N (12 .. 13)),
              Second    => 0,
              Time_Zone => 0);
      begin
         return Stabbypossum_Spool_Helpers.V2_Timestamp
           (Long_Long_Integer (Start - Epoch)) * 1_000_000;
      end;
   exception
      when others =>
         return 0;
   end Minute_Bucket_Start;

   function Month_Bucket
     (Value : Stabbypossum_Spool_Helpers.V2_Timestamp) return String
   is
      Image : constant String := Timestamp_Image (Value);
   begin
      return Image (Image'First .. Image'First + 3)
        & Image (Image'First + 5 .. Image'First + 6);
   end Month_Bucket;

   function State_Root
     (Partition : Partition_Handle;
      State     : V2_State) return String
   is
      Root : constant String :=
        Join (To_String (Partition.Root), State_Name (State));
   begin
      if Stabbypossum_Spool_Helpers.V2_State_Uses_Generation (State) then
         return Join (Root, To_String (Partition.Generation));
      end if;
      return Root;
   end State_Root;

   function Bucket_Root
     (Partition : Partition_Handle;
      State     : V2_State;
      Due_Us    : Stabbypossum_Spool_Helpers.V2_Timestamp) return String is
   begin
      if Stabbypossum_Spool_Helpers.V2_State_Uses_Minute_Bucket (State) then
         return Join (State_Root (Partition, State), Minute_Bucket (Due_Us));
      elsif Stabbypossum_Spool_Helpers.V2_State_Uses_Month_Bucket (State) then
         return Join (State_Root (Partition, State), Month_Bucket (Due_Us));
      end if;
      return State_Root (Partition, State);
   end Bucket_Root;

   function Queue_Path
     (Partition : Partition_Handle;
      State     : V2_State;
      Queue_ID  : String;
      Due_Us    : Stabbypossum_Spool_Helpers.V2_Timestamp) return String
   is
      Metadata : constant Stabbypossum_Spool_Helpers.V2_Queue_ID_Metadata :=
        Stabbypossum_Spool_Helpers.Parse_V2_Queue_ID (Queue_ID);
      Shard : constant Character :=
        Stabbypossum_Spool_Helpers.V2_Shard
          (Metadata.Timestamp_Us, Metadata.Sequence);
   begin
      return Join
        (Join (Bucket_Root (Partition, State, Due_Us), String'(1 => Shard)),
         Queue_ID & ".json");
   end Queue_Path;

   function Scheduler_Key (Partition : Partition_Handle) return String is
     (To_String (Partition.Base) & ASCII.NUL & To_String (Partition.Name));

   --  A step whose outcome on the disk could not be confirmed.  Nothing
   --  is stopped for it: the spool is its folders, and the next pass of
   --  each folder's thread finds the control wherever it really is --
   --  still in the source, or already in the target, where a redo only
   --  drops the source.  The partition used to be shut until a restart.
   procedure Invalidate_Runtime
     (Partition : in out Partition_Handle;
      Where     : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "spool-v2.io", Event => "transition-unconfirmed",
         Reason => "spool-step-outcome-unconfirmed",
         File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
         Site => "xulf-5d0e2b7a-91c4-4f63-b8a2-7e4c1d9f3a60",
         Extra => Stabbypossum_Log.Field ("partition", Scheduler_Key (Partition))
           & Stabbypossum_Log.Field ("generation", To_String (Partition.Generation))
           & Stabbypossum_Log.Field ("where", Where)
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "partition,generation,where,retry");
   end Invalidate_Runtime;

   --  The step is over for this job; its control stays on the disk, and
   --  the folder's next pass reads it from there.
   procedure Drop_Claim
     (Partition : Partition_Handle;
      Job       : in out Physical_Job)
   is
      pragma Unreferenced (Partition);
   begin
      Job.Valid := False;
   end Drop_Claim;

   function Create_Directory (Base, Path : String) return Boolean is
      Status : Stabbypossum_FS.Mutation_Status;
   begin
      Stabbypossum_FS.Durable_Create_Spool_Path_Under
        (Base, Path, Status);
      return Status = Stabbypossum_FS.Mutation_Succeeded;
   end Create_Directory;

   --  Wake the thread that now has something to do.  The folder the
   --  payload landed in is the thread's name, so this is no longer a
   --  mapping that can drift: it is the folder itself.
   procedure Announce (Partition : Partition_Handle; Target : V2_State) is
      pragma Unreferenced (Partition);
   begin
      if Target in Stabbypossum_Spool_Helpers.V2_Worker_Folder then
         Stabbypossum_Spool_Wakeup.Signal (Target);
      end if;
   end Announce;

   function Create_Shards (Base, Root : String) return Boolean is
   begin
      for Shard in Character range '0' .. '9' loop
         if not Create_Directory (Base, Join (Root, String'(1 => Shard))) then
            return False;
         end if;
      end loop;
      for Shard in Character range 'A' .. 'F' loop
         if not Create_Directory (Base, Join (Root, String'(1 => Shard))) then
            return False;
         end if;
      end loop;
      return True;
   end Create_Shards;

   function Ensure_State_Leaf
     (Partition : Partition_Handle;
      State     : V2_State;
      Due_Us    : Stabbypossum_Spool_Helpers.V2_Timestamp) return Boolean
   is
      Base : constant String := To_String (Partition.Base);
      Root : constant String := Bucket_Root (Partition, State, Due_Us);
   begin
      return Create_Directory (Base, Root)
        and then Create_Shards (Base, Root);
   end Ensure_State_Leaf;

   function Initialize
     (Base       : String;
      Partition  : String;
      Generation : String;
      Handle     : out Partition_Handle) return Boolean
   is
      Spool_Root : constant String := Join (Base, "spool");
      Root       : constant String := Join (Spool_Root, Partition);
      Candidate  : constant Partition_Handle :=
        (Base       => To_Unbounded_String (Base),
         Root       => To_Unbounded_String (Root),
         Name       => To_Unbounded_String (Partition),
         Generation => To_Unbounded_String (Generation),
         Valid      => False);
      Result : Partition_Handle := Candidate;
   begin
      Handle := Candidate;
      if not Stabbypossum_FS.Path_Allowed (Base, Base)
        or else not Stabbypossum_Spool_Helpers.Valid_V2_Queue_ID (Generation)
        or else
          not Stabbypossum_Spool_Helpers.Valid_V2_Partition (Partition)
        or else not Create_Directory (Base, Spool_Root)
        or else not Create_Directory (Base, Root)
      then
         return False;
      end if;

      for State in V2_State loop
         if not Create_Directory
           (Base, Join (Root, State_Name (State)))
         then
            return False;
         end if;
      end loop;

      --  A flat state owns its shards; a bucketed one gets them when a
      --  bucket is first needed.
      for State in V2_State loop
         if Stabbypossum_Spool_Helpers.V2_State_Shape_Of (State) =
           Stabbypossum_Spool_Helpers.V2_Flat
           and then not Create_Shards (Base, State_Root (Candidate, State))
         then
            return False;
         end if;
      end loop;

      Result.Valid := True;
      Handle := Result;
      return True;
   exception
      when others =>
         Handle := Candidate;
         return False;
   end Initialize;

   --  The folders are made, and checked, at start-up: Normalize_Layout
   --  runs Initialize on every partition.  During work nothing makes
   --  them again.  It used to: every pass of every folder thread ran
   --  Initialize on every partition, and every move made its target's
   --  sixteen shards, each one a probe, a chmod and two fsyncs -- on NFS
   --  a round trip to the NAS each, some twelve thousand a second for an
   --  idle server.  A step that finds the folder it writes into missing
   --  -- a minute bucket not used yet, or a folder somebody removed --
   --  makes it then, says so, and is tried once more.

   --  A directory made the first time it is needed and only looked at
   --  after: one probe, no chmod and no fsync, for one that is there.
   function Ensure_Directory (Base, Path : String) return Boolean is
     (Stabbypossum_FS.Probe_Path_Under (Base, Path) =
        Stabbypossum_FS.Probe_Present
      or else Create_Directory (Base, Path));

   --  Asked only after a step failed: is the folder the file was going
   --  into missing?
   function Folder_Missing
     (Partition : Partition_Handle;
      Path      : String) return Boolean is
     (Stabbypossum_FS.Probe_Path_Under
        (To_String (Partition.Base),
         Ada.Directories.Containing_Directory (Path)) =
      Stabbypossum_FS.Probe_Missing);

   --  Makes the folder of State that Due_Us names, with its shards; when
   --  more than that is gone, the partition's whole layout first, as at
   --  start-up.  A minute bucket used for the first time is ordinary and
   --  said at debug; any other folder found missing was removed while
   --  the server ran, and is said as a warning.
   function Repair_Folder
     (Partition : Partition_Handle;
      State     : V2_State;
      Due_Us    : V2_Timestamp;
      Path      : String) return Boolean
   is
      Base : constant String := To_String (Partition.Base);
      New_Bucket : constant Boolean :=
        Stabbypossum_Spool_Helpers.V2_State_Shape_Of (State) /=
          Stabbypossum_Spool_Helpers.V2_Flat
        and then Stabbypossum_FS.Probe_Path_Under
          (Base, State_Root (Partition, State)) = Stabbypossum_FS.Probe_Present;
      Whole : Partition_Handle;
      Made : Boolean := Ensure_State_Leaf (Partition, State, Due_Us);
   begin
      if not Made then
         Made := Initialize
             (Base, To_String (Partition.Name),
              To_String (Partition.Generation), Whole)
           and then Ensure_State_Leaf (Partition, State, Due_Us);
      end if;
      if not Made then
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.layout", Event => "folder-repair-failed",
            Reason => "folder-not-creatable",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-8e3b1d56-27c4-4f9a-a0d8-5c61e2b97f34",
            Extra => Stabbypossum_Log.Field ("partition", To_String (Partition.Name))
              & Stabbypossum_Log.Field ("folder", State_Name (State))
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "partition,folder,path,retry");
      elsif New_Bucket then
         Stabbypossum_Log.Debug_XULF
           (Context => "spool-v2.layout", Event => "bucket-created",
            Reason => "first-use",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-1f7a9c42-6b3e-4d85-9e20-b4c8d1a63f57",
            Extra => Stabbypossum_Log.Field ("partition", To_String (Partition.Name))
              & Stabbypossum_Log.Field ("folder", State_Name (State))
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "partition,folder,path,retry");
      else
         Stabbypossum_Log.Warn_XULF
           (Context => "spool-v2.layout", Event => "folder-repaired",
            Reason => "folder-missing-at-move",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-c94d2e17-5a8b-4f36-b1e9-7d03a6f2c58e",
            Extra => Stabbypossum_Log.Field ("partition", To_String (Partition.Name))
              & Stabbypossum_Log.Field ("folder", State_Name (State))
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "partition,folder,path,retry");
      end if;
      return Made;
   end Repair_Folder;

   --  The one move of a control between folders.  A target folder found
   --  missing is made and the move tried once more; nothing else about
   --  the move changes.
   procedure Move_File
     (Partition   : Partition_Handle;
      Source      : String;
      Target      : V2_State;
      Target_Path : String;
      Due_Us      : V2_Timestamp;
      Value       : String;
      Status      : out Stabbypossum_FS.Mutation_Status)
   is
      Base : constant String := To_String (Partition.Base);
   begin
      Stabbypossum_FS.Durable_Move_Spool_File_Under
        (Base, Source, Target_Path, To_String (Partition.Generation), Value,
         Status);
      if Status = Stabbypossum_FS.Source_Missing
        and then Folder_Missing (Partition, Target_Path)
        and then Repair_Folder (Partition, Target, Due_Us, Target_Path)
      then
         Stabbypossum_FS.Durable_Move_Spool_File_Under
           (Base, Source, Target_Path, To_String (Partition.Generation),
            Value, Status);
      end if;
   end Move_File;

   --  The publication into tmp kept in memory: a journal line its
   --  producer waits for, within its budget (doc/spool-memory.md, "Into
   --  tmp").  Body below, with the other moves of the memory states.
   procedure Memory_Publish
     (Partition  : in out Partition_Handle;
      Queue_ID   : String;
      Due_Us     : V2_Timestamp;
      Value      : String;
      Logical_ID : String;
      Job        : out Physical_Job;
      Outcome    : out Publish_Status);

   procedure Publish_Typed
     (Partition : in out Partition_Handle;
      Queue_ID  : String;
      Due_Us    : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Target    : V2_State;
      Reason    : V2_Reason;
      Value     : String;
      Job       : out Physical_Job;
      Outcome   : out Publish_Status;
      Logical_ID : String := "")
   is
      Status : Stabbypossum_FS.Mutation_Status;
      Tmp_Path : constant String := Queue_Path
        (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Queue_ID, Due_Us);
      Target_Path : constant String := Queue_Path
        (Partition, Target, Queue_ID, Due_Us);
      type Publication_Step is
        (Validate_And_Prepare, Write_Temporary, Rename_To_State,
         Cleanup_Temporary);
      Step : Publication_Step := Validate_And_Prepare;

      procedure Log_Failure (Reason : String) is
      begin
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.io", Event => "publication-failed",
            Reason => Reason,
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-fbca82d2-6fba-4454-8d40-3d52b4537b65",
            Extra => Stabbypossum_Log.Field ("action", Publication_Step'Image (Step))
              & Stabbypossum_Log.Field ("source", Tmp_Path)
              & Stabbypossum_Log.Field ("target", Target_Path)
              & Stabbypossum_Log.Field ("queue-id", Queue_ID)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "action,source,target,queue-id,retry");
      end Log_Failure;
   begin
      Job := (Queue_ID => Null_Unbounded_String,
              State_Value => Stabbypossum_Spool_Helpers.V2_Tmp,
              Due_Value => 0,
              Payload_Data => Null_Unbounded_String,
              Valid => False,
              others => <>);
      if not Partition.Valid
        or else not Stabbypossum_Spool_Helpers.Valid_V2_Queue_ID (Queue_ID)
        or else not Stabbypossum_Spool_Helpers.V2_Transition_Allowed
          (Stabbypossum_Spool_Helpers.V2_Tmp, Target, Reason)
      then
         Outcome := Invalid_Publication;
         return;
      end if;

      --  tmp is a memory state once the spool has started; before, in
      --  the server, nothing is taken, so nothing lands in a folder the
      --  tmp worker has already listed.
      if Uses_Memory (Stabbypossum_Spool_Helpers.V2_Tmp) then
         Memory_Publish
           (Partition, Queue_ID, Due_Us, Value, Logical_ID, Job, Outcome);
         return;
      elsif Server_Mode then
         Outcome := Publication_Starting;
         return;
      end if;

      Step := Write_Temporary;
      Stabbypossum_FS.Write_Durable_New_Spool_File_Under
        (To_String (Partition.Base), Tmp_Path, Value, Status);
      if Status = Stabbypossum_FS.IO_Failure
        and then Folder_Missing (Partition, Tmp_Path)
        and then Repair_Folder
          (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Due_Us, Tmp_Path)
      then
         Stabbypossum_FS.Write_Durable_New_Spool_File_Under
           (To_String (Partition.Base), Tmp_Path, Value, Status);
      end if;
      if Status = Stabbypossum_FS.Ambiguous_Result then
         --  Never an uncertain answer: the disk says whether the control
         --  entered tmp.  There, it was published; missing, it was not.
         Log_Failure ("ambiguous-write-settled-from-disk");
         Status :=
           (if Stabbypossum_FS.Probe_Path_Under
                 (To_String (Partition.Base), Tmp_Path) = Stabbypossum_FS.Probe_Present
            then Stabbypossum_FS.Mutation_Succeeded
            else Stabbypossum_FS.IO_Failure);
      end if;
      if Status /= Stabbypossum_FS.Mutation_Succeeded then
         Log_Failure (Stabbypossum_FS.Mutation_Status'Image (Status));
         if Status = Stabbypossum_FS.Target_Exists then
            Outcome := Control_Already_Exists;
         else
            Outcome := Publication_IO_Failure;
         end if;
         return;
      end if;

      --  Publication ends here.  The payload is durable under tmp, and
      --  tmp has a thread of its own that decides where it goes: the
      --  publisher used to make that decision and do the rename, which
      --  made it the one folder in the spool nobody owned.
      --
      --  Target_Path is still composed above and still named in the
      --  failure log, because what the producer intended is worth
      --  reading when a publication fails -- it is simply not what
      --  moves the file any more.

      Job := (Queue_ID => To_Unbounded_String (Queue_ID),
              State_Value => Stabbypossum_Spool_Helpers.V2_Tmp,
              Due_Value => Due_Us,
              Payload_Data => To_Unbounded_String (Value),
              Valid => True,
              others => <>);
      Outcome := Control_Published;
      Announce (Partition, Stabbypossum_Spool_Helpers.V2_Tmp);
      Stabbypossum_Delivery_Receipts.Follow
        (To_String (Partition.Base), Stabbypossum_Spool_Helpers.V2_Tmp,
         Queue_ID, Value);
   exception
      when Failure : others =>
         Log_Failure (Ada.Exceptions.Exception_Name (Failure));
         Invalidate_Runtime (Partition, GNAT.Source_Info.Source_Location);
         Outcome := Publication_Ambiguous;
   end Publish_Typed;

   function Publish
     (Partition : in out Partition_Handle;
      Queue_ID  : String;
      Due_Us    : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Target    : V2_State;
      Reason    : V2_Reason;
      Value     : String;
      Job       : out Physical_Job) return Boolean
   is
      Outcome : Publish_Status;
   begin
      Publish_Typed
        (Partition, Queue_ID, Due_Us, Target, Reason, Value, Job, Outcome);
      return Outcome = Control_Published;
   end Publish;

   procedure Memory_Move
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Target    : V2_State;
      Reason    : V2_Reason;
      Due_Us    : V2_Timestamp;
      Payload   : String;
      Status    : out Transition_Status);

   function Move
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Target    : V2_State;
      Reason    : V2_Reason;
      Due_Us    : Stabbypossum_Spool_Helpers.V2_Timestamp) return Boolean
   is
      Status : Stabbypossum_FS.Mutation_Status;
      Source_Path : constant String := Queue_Path
        (Partition, Job.State_Value, To_String (Job.Queue_ID), Job.Due_Value);
      Target_Path : constant String := Queue_Path
        (Partition, Target, To_String (Job.Queue_ID), Due_Us);
   begin
      if not Partition.Valid or else not Job.Valid
        or else not Stabbypossum_Spool_Helpers.V2_Transition_Allowed
          (Job.State_Value, Target, Reason)
      then
         return False;
      end if;
      Move_File
        (Partition, Source_Path, Target, Target_Path, Due_Us, "", Status);
      if Status = Stabbypossum_FS.Mutation_Succeeded then
         Job.State_Value := Target;
         Job.Due_Value := Due_Us;
         --  Wake the thread of the folder the payload just landed in,
         --  not the one it came from.  Not for a lane full: its room is
         --  woken by the lane, and its receipt stays Sending.
         if Reason /= Stabbypossum_Spool_Helpers.V2_Lane_Full then
            Announce (Partition, Target);
            Stabbypossum_Delivery_Receipts.Follow
              (To_String (Partition.Base), Target, To_String (Job.Queue_ID),
               To_String (Job.Payload_Data));
         end if;
         return True;
      end if;
      if Status = Stabbypossum_FS.Ambiguous_Result then
         Invalidate_Runtime (Partition, GNAT.Source_Info.Source_Location);
         Drop_Claim (Partition, Job);
      end if;
      return False;
   end Move;

   function Replace
     (Partition : in out Partition_Handle;
      Job       : Physical_Job;
      Value     : String) return Boolean
   is
      Status : Stabbypossum_FS.Mutation_Status;
      Path : constant String := Queue_Path
        (Partition, Job.State_Value, To_String (Job.Queue_ID), Job.Due_Value);
   begin
      if not Partition.Valid or else not Job.Valid
        or else Job.State_Value not in Stabbypossum_Spool_Helpers.V2_Ingress
                                      | Stabbypossum_Spool_Helpers.V2_Validation
      then
         return False;
      end if;
      Stabbypossum_FS.Durable_Replace_Exact_Spool_File_Under
        (To_String (Partition.Base), Path,
         To_String (Partition.Generation), Value, Status);
      if Status = Stabbypossum_FS.Ambiguous_Result then
         Invalidate_Runtime (Partition, GNAT.Source_Info.Source_Location);
      end if;
      return Status = Stabbypossum_FS.Mutation_Succeeded;
   end Replace;

   function Acknowledge
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job) return Boolean
   is
      Status : Stabbypossum_FS.Mutation_Status;
      Path : constant String := Queue_Path
        (Partition, Job.State_Value, To_String (Job.Queue_ID), Job.Due_Value);
   begin
      if not Partition.Valid or else not Job.Valid
        or else Job.State_Value not in V2_Worker_Folder
        or else not Stabbypossum_Spool_Helpers.V2_Can_Acknowledge
          (Job.State_Value)
      then
         return False;
      end if;
      Stabbypossum_FS.Durable_Unlink_Spool_File_Under
        (To_String (Partition.Base), Path, Status);
      if Status = Stabbypossum_FS.Mutation_Succeeded then
         Job.Valid := False;
         return True;
      end if;
      if Status = Stabbypossum_FS.Ambiguous_Result then
         Invalidate_Runtime (Partition, GNAT.Source_Info.Source_Location);
         Drop_Claim (Partition, Job);
      end if;
      return False;
   end Acknowledge;

   procedure Open_Partition
     (Base       : String;
      Partition  : String;
      Generation : String;
      Handle     : out Partition_Handle;
      Status     : out Open_Status)
   is
   begin
      Handle :=
        (Base         => Null_Unbounded_String,
         Root         => Null_Unbounded_String,
         Name         => Null_Unbounded_String,
         Generation   => Null_Unbounded_String,
         Valid        => False);
      if not Stabbypossum_FS.Path_Allowed (Base, Base)
        or else not Stabbypossum_Spool_Helpers.Valid_V2_Queue_ID (Generation)
        or else
          not Stabbypossum_Spool_Helpers.Valid_V2_Partition (Partition)
      then
         Status := Invalid_Partition;
      elsif Stabbypossum_FS.Probe_Path_Under
          (Base, Join (Join (Base, "spool"), Partition)) /=
        Stabbypossum_FS.Probe_Missing
      then
         --  There: its folders were made at start-up, or when it was
         --  born, and a step that finds one gone makes it again.
         Attach_Partition (Base, Partition, Generation, Handle, Status);
      elsif Initialize (Base, Partition, Generation, Handle) then
         Status := Partition_Opened;
      else
         Status := Partition_IO_Failure;
      end if;
   exception
      when others =>
         Handle.Valid := False;
         Status := Partition_IO_Failure;
   end Open_Partition;

   procedure Attach_Partition
     (Base       : String;
      Partition  : String;
      Generation : String;
      Handle     : out Partition_Handle;
      Status     : out Open_Status)
   is
   begin
      Handle :=
        (Base       => To_Unbounded_String (Base),
         Root       => To_Unbounded_String
           (Join (Join (Base, "spool"), Partition)),
         Name       => To_Unbounded_String (Partition),
         Generation => To_Unbounded_String (Generation),
         Valid      => False);
      if not Stabbypossum_FS.Path_Allowed (Base, Base)
        or else not Stabbypossum_Spool_Helpers.Valid_V2_Queue_ID (Generation)
        or else not Stabbypossum_Spool_Helpers.Valid_V2_Partition (Partition)
      then
         Status := Invalid_Partition;
         return;
      end if;
      Handle.Valid := True;
      Status := Partition_Opened;
   exception
      when others =>
         Handle.Valid := False;
         Status := Partition_IO_Failure;
   end Attach_Partition;

   function Is_Open (Partition : Partition_Handle) return Boolean is
     (Partition.Valid);

   function Partition_Name (Partition : Partition_Handle) return String is
     (To_String (Partition.Name));

   function Generation (Partition : Partition_Handle) return String is
     (To_String (Partition.Generation));

   --  A logical identity is a file on the disk, logical/<id> in the
   --  partition, holding the queue id of the control that carries it --
   --  or, while a publication is under way, "pending <generation>".
   --  Whether the identity is taken is what the disk says of that
   --  control: nothing is remembered, so nothing has to be forgotten.
   function Logical_Root (Partition : Partition_Handle) return String is
     (Join (To_String (Partition.Root), "logical"));

   --  Only asked of a non-empty identity; an empty one names no file.
   function Marker_Path
     (Partition : Partition_Handle; Logical_ID : String) return String is
     (if Logical_ID = "" then Logical_Root (Partition)
      else Join (Logical_Root (Partition), Logical_ID));

   --  The folder a control is in, read off the disk.
   procedure Locate_Control
     (Partition : Partition_Handle;
      Queue_ID  : String;
      Found     : out Boolean;
      State     : out V2_State;
      Path      : out Unbounded_String)
   is
      Metadata : constant Stabbypossum_Spool_Helpers.V2_Queue_ID_Metadata :=
        Stabbypossum_Spool_Helpers.Parse_V2_Queue_ID (Queue_ID);
   begin
      Found := False;
      State := Stabbypossum_Spool_Helpers.V2_Terminal;
      Path := Null_Unbounded_String;
      if not Metadata.Valid then
         return;
      end if;
      declare
         Shard : constant String (1 .. 1) :=
           (1 => Stabbypossum_Spool_Helpers.V2_Shard
                   (Metadata.Timestamp_Us, Metadata.Sequence));
         File : constant String := Queue_ID & ".json";
      begin
         for Candidate in V2_State loop
            declare
               Root : constant String := State_Root (Partition, Candidate);
               Bucketed : constant Boolean :=
                 Stabbypossum_Spool_Helpers.V2_State_Uses_Minute_Bucket (Candidate)
                 or else Stabbypossum_Spool_Helpers.V2_State_Uses_Month_Bucket
                   (Candidate);

               procedure Look (Bucket_Path : String;
                               Name        : String;
                               Kind        : Stabbypossum_FS.Filesystem_Entry_Kind)
               is
                  pragma Unreferenced (Name);
                  Here : constant String :=
                    Join (Join (Bucket_Path, Shard), File);
               begin
                  if not Found
                    and then Kind = Stabbypossum_FS_Helpers.Entry_Directory
                    and then Ada.Directories.Exists (Here)
                  then
                     Found := True;
                     State := Candidate;
                     Path := To_Unbounded_String (Here);
                  end if;
               end Look;
            begin
               if Ada.Directories.Exists (Root) then
                  if Bucketed then
                     if Stabbypossum_FS.Scan_Immediate_Entries_Under
                       (Root, Look'Access)
                     then
                        null;
                     end if;
                  elsif Ada.Directories.Exists
                    (Join (Join (Root, Shard), File))
                  then
                     Found := True;
                     State := Candidate;
                     Path := To_Unbounded_String
                       (Join (Join (Root, Shard), File));
                  end if;
               end if;
            end;
            exit when Found;
         end loop;
      end;
   end Locate_Control;

   --  What a control in State, carrying Envelope, says of its identity.
   function Presence_Of
     (State    : V2_State;
      Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope)
      return Stabbypossum_Spool_Helpers.V2_Logical_Presence is
   begin
      if State = Stabbypossum_Spool_Helpers.V2_Terminal
        and then Stabbypossum_Spool_Envelope.V2.Source (Envelope) =
          Stabbypossum_Spool_Envelope_Helpers.Legacy_Import_Source
      then
         --  A terminal legacy control keeps its import identity, or every
         --  retry would make another terminal copy of the same v1 job.
         return Stabbypossum_Spool_Helpers.V2_Logical_Live;
      elsif State = Stabbypossum_Spool_Helpers.V2_Terminal
        and then Stabbypossum_Spool_Envelope.V2.Form (Envelope) =
          Stabbypossum_Spool_Envelope_Helpers.Acquired_Form
      then
         return Stabbypossum_Spool_Helpers.V2_Logical_Acquired_Quarantine;
      elsif State in V2_Worker_Folder
        and then Stabbypossum_Spool_Helpers.V2_Is_Schedulable (State)
      then
         return Stabbypossum_Spool_Helpers.V2_Logical_Live;
      end if;
      return Stabbypossum_Spool_Helpers.V2_Logical_Absent;
   end Presence_Of;

   function Marker_Presence
     (Partition : Partition_Handle;
      Content   : String) return Stabbypossum_Spool_Helpers.V2_Logical_Presence
   is
      Pending : constant String := "pending ";
   begin
      if Content'Length > Pending'Length
        and then Content (Content'First .. Content'First + Pending'Length - 1)
          = Pending
      then
         --  A publication of this process still under way holds it, and
         --  its line is not known durable yet: a second one is told to
         --  try again, never that it is there (doc/spool-memory.md).  One
         --  of a process that is gone holds nothing.
         return
           (if Content (Content'First + Pending'Length .. Content'Last)
                 = To_String (Partition.Generation)
            then Stabbypossum_Spool_Helpers.V2_Logical_In_Flight
            else Stabbypossum_Spool_Helpers.V2_Logical_Absent);
      end if;
      declare
         Found : Boolean;
         State : V2_State;
         Path : Unbounded_String;
         Value : Unbounded_String;
         Read_Status : Stabbypossum_FS.Bounded_Read_Status;
         Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
         Decoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      begin
         Locate_Control (Partition, Content, Found, State, Path);
         if not Found then
            --  Not in any folder: in a memory state, where no file shows
            --  it.  The marker is the identity's, and taken, until the
            --  message ends: the end removes it, once the end is on the
            --  disk; one a stop left behind keeps refusing a duplicate
            --  of a message that ended.
            return Stabbypossum_Spool_Helpers.V2_Logical_Live;
         end if;
         Stabbypossum_FS.Read_Exact_File_Under
           (To_String (Partition.Base), To_String (Path),
            Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes,
            Value, Read_Status);
         if Read_Status /= Stabbypossum_FS.Read_Succeeded then
            --  It is there; what it is cannot be read now.  Held, so that
            --  a duplicate is refused rather than let in.
            return Stabbypossum_Spool_Helpers.V2_Logical_Live;
         end if;
         Stabbypossum_Spool_Envelope.V2.Decode
           (To_String (Value), State, Content, Envelope, Decoded);
         if Decoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK then
            return
              (if State = Stabbypossum_Spool_Helpers.V2_Terminal
               then Stabbypossum_Spool_Helpers.V2_Logical_Absent
               else Stabbypossum_Spool_Helpers.V2_Logical_Live);
         end if;
         return Presence_Of (State, Envelope);
      end;
   end Marker_Presence;

   function Read_Marker
     (Partition : Partition_Handle;
      Logical_ID : String;
      Exists : out Boolean) return String
   is
      Value : Unbounded_String;
      Read_Status : Stabbypossum_FS.Bounded_Read_Status;
   begin
      Stabbypossum_FS.Read_Exact_File_Under
        (To_String (Partition.Base), Marker_Path (Partition, Logical_ID),
         4_096, Value, Read_Status);
      Exists := Read_Status /= Stabbypossum_FS.Read_Not_Found;
      return To_String (Value);
   end Read_Marker;

   function Logical_Presence
     (Partition  : Partition_Handle;
      Logical_ID : String)
      return Stabbypossum_Spool_Helpers.V2_Logical_Presence
   is
      Exists : Boolean;
   begin
      if Logical_ID = ""
        or else not Stabbypossum_Spool_Helpers.Valid_V2_Logical_ID (Logical_ID)
      then
         return Stabbypossum_Spool_Helpers.V2_Logical_Absent;
      end if;
      declare
         Content : constant String := Read_Marker (Partition, Logical_ID, Exists);
      begin
         if not Exists then
            return Stabbypossum_Spool_Helpers.V2_Logical_Absent;
         end if;
         return Marker_Presence (Partition, Content);
      end;
   end Logical_Presence;

   --  Taking an identity is one create that never overwrites: of two
   --  publishers only one creates the file.  A marker that holds nothing
   --  any more is first renamed away -- one rename, so only one of two
   --  publishers moves it -- and then created again.
   procedure Reserve_Logical_Publication
     (Partition  : Partition_Handle;
      Logical_ID : String;
      Decision   : out Stabbypossum_Spool_Helpers.V2_Logical_Decision)
   is
      Base : constant String := To_String (Partition.Base);
      Marker : constant String := Marker_Path (Partition, Logical_ID);
      Pending : constant String := "pending " & To_String (Partition.Generation);
      Mutation : Stabbypossum_FS.Mutation_Status;
   begin
      if not Stabbypossum_Spool_Helpers.Valid_V2_Logical_ID (Logical_ID) then
         Decision := Stabbypossum_Spool_Helpers.V2_Invalid_Logical_Identity;
         return;
      elsif Logical_ID = "" then
         Decision := Stabbypossum_Spool_Helpers.V2_No_Logical_Identity;
         return;
      end if;
      Decision := Stabbypossum_Spool_Helpers.Decide_V2_Logical_Identity
        (Logical_ID, Logical_Presence (Partition, Logical_ID));
      if Decision /= Stabbypossum_Spool_Helpers.V2_Logical_Available then
         return;
      end if;
      if not Ensure_Directory (Base, Logical_Root (Partition)) then
         Decision := Stabbypossum_Spool_Helpers.V2_Invalid_Logical_Identity;
         return;
      end if;
      declare
         Exists : Boolean;
         Old : constant String := Read_Marker (Partition, Logical_ID, Exists);
         pragma Unreferenced (Old);
      begin
         if Exists then
            Stabbypossum_FS.Durable_Rename_No_Replace_Under
              (Base, Marker,
               Marker & "." & To_String (Partition.Generation) & ".stale",
               Mutation);
            if Mutation = Stabbypossum_FS.Mutation_Succeeded then
               Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                 (Base,
                  Marker & "." & To_String (Partition.Generation) & ".stale",
                  Mutation);
            end if;
         end if;
      end;
      Stabbypossum_FS.Write_Durable_New_Spool_File_Under
        (Base, Marker, Pending, Mutation);
      if Mutation /= Stabbypossum_FS.Mutation_Succeeded then
         --  The disk says whose the identity is.  A marker holding this
         --  publication's own reservation is this publication's -- an
         --  unconfirmed write that was done; any other content is another
         --  publisher's, which took it first.
         declare
            Exists : Boolean;
            Content : constant String :=
              Read_Marker (Partition, Logical_ID, Exists);
         begin
            if not (Exists and then Content = Pending) then
               Decision := Stabbypossum_Spool_Helpers.Decide_V2_Logical_Identity
                 (Logical_ID, Logical_Presence (Partition, Logical_ID));
               if Decision = Stabbypossum_Spool_Helpers.V2_Logical_Available then
                  Decision := Stabbypossum_Spool_Helpers.V2_Already_Present;
               end if;
            end if;
         end;
      end if;
   end Reserve_Logical_Publication;

   --  Live: the marker now names the control.  Absent: the marker goes,
   --  if it is still the one this publication or this control wrote.
   procedure Register_Logical_Publication
     (Partition  : Partition_Handle;
      Logical_ID : String;
      Presence   : Stabbypossum_Spool_Helpers.V2_Logical_Presence;
      Queue_ID   : String := "")
   is
      Base : constant String := To_String (Partition.Base);
      Marker : constant String := Marker_Path (Partition, Logical_ID);
      Exists : Boolean;
      Mutation : Stabbypossum_FS.Mutation_Status;
   begin
      if Logical_ID = ""
        or else not Stabbypossum_Spool_Helpers.Valid_V2_Logical_ID (Logical_ID)
      then
         return;
      end if;
      declare
         Content : constant String := Read_Marker (Partition, Logical_ID, Exists);
         Ours : constant Boolean :=
           Content = "pending " & To_String (Partition.Generation)
           or else (Queue_ID /= "" and then Content = Queue_ID);
      begin
         if Presence = Stabbypossum_Spool_Helpers.V2_Logical_Absent then
            if Exists and then Ours then
               Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                 (Base, Marker, Mutation);
            end if;
         elsif Queue_ID /= "" then
            --  Only the publication's own pending marker is rewritten.  A
            --  marker gone is not made again: the message ended between
            --  its line being durable and this, and its end took the
            --  marker away; making it again would refuse its identity for
            --  ever.
            if Exists and then Ours then
               --  Replace only: a marker that is gone is never made again.
               --  Nothing removes this one between the read above and the
               --  replace: its message is still in its publisher's hands
               --  (named before it is queued, so no end has run), a
               --  reservation leaves a pending marker of this process and
               --  a live one alone, and only this publisher lets its own
               --  pending marker go.
               Stabbypossum_FS.Durable_Replace_Exact_Spool_File_Under
                 (Base, Marker, To_String (Partition.Generation), Queue_ID,
                  Mutation);
            end if;
         end if;
      end;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.io", Event => "logical-marker-failed",
            Reason => Ada.Exceptions.Exception_Name (Error),
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-9a2f6c18-7d3e-4b05-8c61-e4b7d0a5f293",
            Extra => Stabbypossum_Log.Field ("logical-id", Logical_ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "logical-id,retry");
   end Register_Logical_Publication;

   --  How many files wait in the entry folders -- tmp, ingress and
   --  validation, see V2_Counts_For_Admission -- of every partition under
   --  Base, read off the disk.  It stops counting once the limit is reached.
   function Entry_Files (Base : String) return Natural is
      Limit : constant Natural :=
        Stabbypossum_Sanitization_Helpers.Max_Global_Acquired_Files;
      Count : Natural := 0;

      procedure Walk (Path : String; Depth : Natural) is
         procedure Visit
           (Child : String;
            Name  : String;
            Kind  : Stabbypossum_FS.Filesystem_Entry_Kind) is
         begin
            if Count >= Limit then
               return;
            elsif Kind = Stabbypossum_FS_Helpers.Entry_Ordinary_File then
               if Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name (Name) then
                  Count := Count + 1;
               end if;
            elsif Kind = Stabbypossum_FS_Helpers.Entry_Directory
              and then Depth > 0
            then
               Walk (Child, Depth - 1);
            end if;
         end Visit;
      begin
         if Stabbypossum_FS.Scan_Immediate_Entries_Under (Path, Visit'Access) then
            null;
         end if;
      end Walk;

      procedure Partition
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         pragma Unreferenced (Name);
      begin
         if Kind = Stabbypossum_FS_Helpers.Entry_Directory then
            for State in Stabbypossum_Spool_Helpers.V2_Tmp
              .. Stabbypossum_Spool_Helpers.V2_Validation
            loop
               declare
                  Root : constant String := Join (Path, State_Name (State));
               begin
                  if Stabbypossum_Spool_Helpers.V2_Counts_For_Admission (State)
                    and then Ada.Directories.Exists (Root)
                  then
                     --  generation, bucket, shard: at most three levels
                     Walk (Root, 3);
                  end if;
               end;
            end loop;
         end if;
      end Partition;

      Spool_Root : constant String := Join (Base, "spool");
   begin
      if Ada.Directories.Exists (Spool_Root)
        and then Stabbypossum_FS.Scan_Immediate_Entries_Under
          (Spool_Root, Partition'Access)
      then
         null;
      end if;
      return Count;
   exception
      when others =>
         return Count;
   end Entry_Files;

   function Publication_Names_Identity return Boolean is
     (Uses_Memory (Stabbypossum_Spool_Helpers.V2_Tmp));

   procedure Publish_Control
     (Partition  : in out Partition_Handle;
      Queue_ID   : String;
      Due_Us     : V2_Timestamp;
      Target     : V2_State;
      Reason     : V2_Reason;
      Payload    : String;
      Status     : out Publish_Status;
      Logical_ID : String := "")
   is
      Job : Physical_Job;
      Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
      Envelope_Status : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
   begin
      --  Which targets a publication may name is the table's answer
      --  and was also written out by hand here, one list that could
      --  disagree with the other.  It did: a delivery published
      --  straight to its door was refused as invalid while the table
      --  said it was fine, and nothing went out.
      if not Partition.Valid
        or else not Stabbypossum_Spool_Helpers.V2_Transition_Allowed
          (Stabbypossum_Spool_Helpers.V2_Tmp, Target, Reason)
      then
         Status := Invalid_Publication;
         return;
      end if;

      if Target = Stabbypossum_Spool_Helpers.V2_Ingress then
         Stabbypossum_Spool_Envelope.V2.Decode
           (Payload, Target, Queue_ID, Envelope, Envelope_Status);
         if Envelope_Status /= Stabbypossum_Spool_Envelope.V2.Envelope_OK
           or else not Stabbypossum_Spool_Envelope.V2.Is_Valid (Envelope)
           or else Stabbypossum_Spool_Envelope.V2.Form (Envelope) /=
             Stabbypossum_Spool_Envelope_Helpers.Acquired_Form
           or else not Partition_Matches_Envelope (Partition, Envelope)
         then
            Status := Invalid_Publication;
            return;
         end if;
         --  A limit on how many files may wait in the entry folders,
         --  counted by reading them.  Past it no file is created, and the
         --  sender tries again later.
         if (if Active
             then Gauges.Backlog (Gauges.G_Tmp)
                  + Gauges.Backlog (Gauges.G_Ingress)
                  + Gauges.Backlog (Gauges.G_Validation)
             else Entry_Files (To_String (Partition.Base)))
           >= Stabbypossum_Sanitization_Helpers.Max_Global_Acquired_Files
         then
            Status := Admission_Global_Full;
            return;
         end if;
      end if;

      Publish_Typed
        (Partition, Queue_ID, Due_Us, Target, Reason, Payload, Job, Status,
         Logical_ID);
   exception
      when others =>
         Status := Publication_IO_Failure;
   end Publish_Control;

   function Empty_Job return Physical_Job is
     ((Queue_ID     => Null_Unbounded_String,
       State_Value  => Stabbypossum_Spool_Helpers.V2_Tmp,
       Due_Value    => 0,
       Payload_Data => Null_Unbounded_String,
       Valid        => False,
       others       => <>));

   function Is_Claimed (Job : Physical_Job) return Boolean is (Job.Valid);

   function Queue_ID (Job : Physical_Job) return String is
     (To_String (Job.Queue_ID));

   function State (Job : Physical_Job) return V2_State is
     (Job.State_Value);

   function Due_Us (Job : Physical_Job) return V2_Timestamp is
     (Job.Due_Value);

   function Payload (Job : Physical_Job) return String is
     (To_String (Job.Payload_Data));

   function State_Of_Name (Name : String; Found : out Boolean)
     return V2_State is
   begin
      for State in V2_State loop
         if State_Name (State) = Name then
            Found := True;
            return State;
         end if;
      end loop;
      Found := False;
      return Stabbypossum_Spool_Helpers.V2_Tmp;
   end State_Of_Name;

   --  A path under Base, as the journal names it: relative, so a basedir
   --  mounted elsewhere still reads.
   function Relative (Base, Path : String) return String is
     (if Path'Length > Base'Length + 1
         and then Path (Path'First .. Path'First + Base'Length - 1) = Base
         and then Path (Path'First + Base'Length) = '/'
      then Path (Path'First + Base'Length + 1 .. Path'Last)
      else Path);

   function Absolute (Base, Path : String) return String is
     (if Path'Length > 0 and then Path (Path'First) = '/' then Path
      else Join (Base, Path));

   function Staging_Path (Queue_ID : String) return String is
     (Join (Journal.Staging_Directory (To_String (Memory_Base)),
            Queue_ID & ".json"));

   procedure Log_Memory
     (Error  : Boolean;
      Event  : String;
      Reason : String;
      Job    : Physical_Job;
      Detail : String := "") is
      Extra : constant String :=
        Stabbypossum_Log.Field ("queue-id", To_String (Job.Queue_ID))
        & Stabbypossum_Log.Field ("state", State_Name (Job.State_Value))
        & Stabbypossum_Log.Field ("detail", (if Detail = "" then "n/a"
                                             else Detail))
        & Stabbypossum_Log.Field ("retry", "true");
   begin
      if Error then
         Stabbypossum_Log.Error_XULF
           (Context => "spool.memory", Event => Event, Reason => Reason,
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 2,
            Site => "xulf-5b8e2c14-9d3a-4f71-a6c0-1e7f4b9d2a85",
            Extra => Extra, Required_Fields => "queue-id,state,detail,retry");
      else
         Stabbypossum_Log.Warn_XULF
           (Context => "spool.memory", Event => Event, Reason => Reason,
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 2,
            Site => "xulf-0e6c3a97-4b1d-4e28-9f53-a7d2c8b16e04",
            Extra => Extra, Required_Fields => "queue-id,state,detail,retry");
      end if;
   end Log_Memory;

   --  The moves of the journal, one per line, for the log at debug: the
   --  stall test reads them to see each state move.
   procedure Log_Move (Job : Physical_Job; From, To : V2_State) is
   begin
      Stabbypossum_Log.Debug_XULF
        (Context => "spool.memory", Event => "moved",
         Reason => "transition",
         File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 3,
         Site => "xulf-7d1f4e92-3c6b-4a08-b5e7-2f9c0a8d6b31",
         Extra => Stabbypossum_Log.Field ("queue-id", To_String (Job.Queue_ID))
           & Stabbypossum_Log.Field ("from", State_Name (From))
           & Stabbypossum_Log.Field ("to", State_Name (To))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "queue-id,from,to,retry");
   end Log_Move;

   --  A new message in tmp, for the log at debug, as a move: the stall
   --  test reads the moves to see how long each message stays.
   procedure Log_Memory_Publish (Job : Physical_Job) is
   begin
      Stabbypossum_Log.Debug_XULF
        (Context => "spool.memory", Event => "moved",
         Reason => "publish",
         File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 24,
         Site => "xulf-2a6f9c13-8e47-4b05-9d1a-7c3e0b5f2d86",
         Extra => Stabbypossum_Log.Field ("queue-id", To_String (Job.Queue_ID))
           & Stabbypossum_Log.Field ("from", "publish")
           & Stabbypossum_Log.Field ("to", "tmp")
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "queue-id,from,to,retry");
   end Log_Memory_Publish;

   --  One line of the journal, as JSON.
   function Line
     (Kind      : String;
      Queue_ID  : String;
      Partition : String;
      From      : V2_State;
      To        : V2_State;
      Reason    : String;
      Due_Us    : V2_Timestamp := 0;
      Payload   : String := "";
      Source    : String := "";
      Target    : String := "";
      Staging   : String := "") return String
   is
      Value : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Value, "k", Kind);
      Stabbypossum_JSON.Set_Field (Value, "m", Queue_ID);
      Stabbypossum_JSON.Set_Field (Value, "pt", Partition);
      Stabbypossum_JSON.Set_Field (Value, "fr", State_Name (From));
      Stabbypossum_JSON.Set_Field (Value, "st", State_Name (To));
      Stabbypossum_JSON.Set_Field (Value, "rs", Reason);
      Stabbypossum_JSON.Set_Field
        (Value, "due",
         Stabbypossum_JSON.Create (Interfaces.Integer_64 (Due_Us)));
      if Payload /= "" then
         Stabbypossum_JSON.Set_Field (Value, "c", Payload);
      end if;
      if Source /= "" then
         Stabbypossum_JSON.Set_Field (Value, "src", Source);
      end if;
      if Target /= "" then
         Stabbypossum_JSON.Set_Field (Value, "tg", Target);
      end if;
      if Staging /= "" then
         Stabbypossum_JSON.Set_Field (Value, "sg", Staging);
      end if;
      return Stabbypossum_JSON.Write (Value);
   end Line;

   --  A place in a memory state, waited for one bounded wait at a time,
   --  as long as it takes: the worker holds its own message meanwhile, so
   --  a full state slows the one before it, visibly, and drops nothing.
   procedure Reserve_Holding
     (Target : V2_State;
      Job    : Physical_Job;
      Bytes  : Long_Long_Integer)
   is
      Granted : Boolean;
      Waits : Natural := 0;
   begin
      loop
         Memory_Queues.Reserve (Memory_Of (Target), Bytes, Place_Wait, Granted);
         exit when Granted;
         Gauges.Doing (Gauge_Of (Job.State_Value), Gauges.Op_Target_Full);
         Waits := Waits + 1;
         if Waits mod 10 = 1 then
            Log_Memory (False, "target-full", "no-place", Job,
                        State_Name (Target));
         end if;
      end loop;
   end Reserve_Holding;

   --  A place in a memory state for a move into it.  A lane is asked
   --  without waiting: a full lane blocks nothing (doc/spool-memory.md),
   --  and its refusal is the caller's to turn into V2_Lane_Full.  Every
   --  other state is waited for, as long as it takes.
   procedure Reserve_For
     (Target  : V2_State;
      Job     : Physical_Job;
      Bytes   : Long_Long_Integer;
      Granted : out Boolean) is
   begin
      if Is_Lane (Target) then
         Memory_Queues.Reserve (Memory_Of (Target), Bytes, 0.0, Granted);
      else
         Reserve_Holding (Target, Job, Bytes);
         Granted := True;
      end if;
   end Reserve_For;

   --  Hands a line, as long as it takes.
   procedure Submit_Holding
     (Text   : String;
      Prev   : Long_Long_Integer;
      Holds  : Boolean;
      Job    : Physical_Job;
      Ticket : out Long_Long_Integer)
   is
      Accepted : Boolean;
   begin
      loop
         Gauges.Doing (Gauge_Of (Job.State_Value), Gauges.Op_Journal_Handoff);
         Journal.Submit (Text, Prev, Holds, Hand_Off_Wait, Ticket, Accepted);
         exit when Accepted;
         Log_Memory (True, "journal-full", "hand-off-timeout", Job);
      end loop;
   end Submit_Holding;

   --  Waits until the line Ticket is on the disk.  There is no giving up:
   --  once handed, the line may be written at any moment, and the step
   --  after it must not run before.  Each wait is bounded and each one
   --  that runs out is an error in the log and on the watchdog.
   --  Settled means one of two answers, and only the writer gives them:
   --  the line is on the disk (True), or its batch was refused whole --
   --  cut from the file, durably, never to be written (False), and the
   --  step it was for did not happen.  Until then each wait is bounded
   --  and said, every tenth at ERROR: the line handed may still be
   --  written at any moment, so the step after it must not run, and must
   --  not be given up either.
   function Await_Durable
     (Ticket : Long_Long_Integer; Job : Physical_Job) return Boolean
   is
      Result : Journal.Outcome;
      Waits : Natural := 0;
   begin
      loop
         Gauges.Doing (Gauge_Of (Job.State_Value), Gauges.Op_Journal_Durable);
         Journal.Await (Ticket, Durable_Wait, Result);
         case Result is
            when Journal.Durable_Line => return True;
            when Journal.Refused_Line =>
               Log_Memory (True, "journal-refused", "line-not-written", Job);
               return False;
            when Journal.Pending_Line =>
               if Waits mod 10 = 0 then
                  Log_Memory (True, "journal-not-durable", "await-timeout", Job,
                              "waits=" & Natural'Image (Waits + 1));
               end if;
               Waits := Waits + 1;
         end case;
      end loop;
   end Await_Durable;

   --  Removes a file that is no longer the message's, until it is gone.
   procedure Unlink_Until_Gone (Path : String; Job : Physical_Job) is
      Status : Stabbypossum_FS.Mutation_Status;
      Waits : Natural := 0;
   begin
      loop
         Gauges.Doing
           (Gauge_Of (Job.State_Value), Gauges.Op_Unlinking_Source);
         Stabbypossum_FS.Durable_Unlink_Spool_File_Under
           (To_String (Memory_Base), Path, Status);
         exit when Status in Stabbypossum_FS.Mutation_Succeeded
                           | Stabbypossum_FS.Source_Missing;
         --  Every tenth failure said, with how many there were.
         if Waits mod 10 = 0 then
            Log_Memory (True, "source-not-removed",
                        Stabbypossum_FS.Mutation_Status'Image (Status), Job,
                        Path & " attempts=" & Natural'Image (Waits + 1));
         end if;
         Waits := Waits + 1;
         delay 1.0;
      end loop;
   end Unlink_Until_Gone;

   function Element_Of
     (Partition : Partition_Handle;
      Job       : Physical_Job;
      State     : V2_State;
      Due_Us    : V2_Timestamp;
      Payload   : String;
      Ticket    : Long_Long_Integer;
      Bytes     : Long_Long_Integer) return Memory_Queues.Message
   is
      pragma Unreferenced (State);
   begin
      return
        (Queue_ID   => Job.Queue_ID,
         Partition  => Partition.Name,
         Due_Us     => Long_Long_Integer (Due_Us),
         Payload    => To_Unbounded_String (Payload),
         Record_Seq => Ticket,
         Bytes      => Bytes,
         Settle_Pending => False);
   end Element_Of;

   --  The move of a job whose source or target is a memory state.  The
   --  job is the caller's until the move is done; then it is the
   --  target's, and the caller's claim ends (a folder target keeps the
   --  claim valid, as a folder move does, harmlessly).
   procedure Memory_Move
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Target    : V2_State;
      Reason    : V2_Reason;
      Due_Us    : V2_Timestamp;
      Payload   : String;
      Status    : out Transition_Status)
   is
      Base : constant String := To_String (Partition.Base);
      Source : constant V2_State := Job.State_Value;
      Queue_ID : constant String := To_String (Job.Queue_ID);
      Bytes : constant Long_Long_Integer := Long_Long_Integer (Payload'Length);
      Reason_Name : constant String := V2_Reason'Image (Reason);
      Ticket : Long_Long_Integer;
   begin
      Status := Transition_IO_Failure;
      if Memory_Rule.Is_Memory (Source) and then Memory_Rule.Is_Memory (Target)
      then
         --  memory -> memory.  The move happens once its line is on the
         --  disk, never before: a line refused never happened, so the
         --  place in the target is given back and the job stays the
         --  caller's, in the source, where the journal still has it.
         declare
            Granted : Boolean;
         begin
            Reserve_For (Target, Job, Bytes, Granted);
            if not Granted then
               Status := Transition_Target_Full;
               return;
            end if;
         end;
         Submit_Holding
           (Line ("move", Queue_ID, To_String (Partition.Name), Source,
                  Target, Reason_Name, Due_Us, Payload),
            Job.Record_Seq, True, Job, Ticket);
         if not Await_Durable (Ticket, Job) then
            Memory_Queues.Release (Memory_Of (Target), Bytes);
            Status := Transition_IO_Failure;
            return;
         end if;
         Memory_Queues.Put
           (Memory_Of (Target),
            Element_Of (Partition, Job, Target, Due_Us, Payload, Ticket,
                        Bytes));
         Memory_Queues.Release (Memory_Of (Source), Job.Bytes);
         Log_Move (Job, Source, Target);
         Job.State_Value := Target;
         Job.Valid := False;
         Status := Transition_Succeeded;

      elsif Memory_Rule.Is_Memory (Source)
        and then Target in Stabbypossum_Spool_Helpers.V2_Delivered
                         | Stabbypossum_Spool_Helpers.V2_Sent
      then
         --  memory -> delivered, which keeps no file.  Waited for: the
         --  logical identity of the message is let go after this returns,
         --  and must not be while the journal could still say the message
         --  is alive.  A line refused never happened: the job stays the
         --  caller's.
         Submit_Holding
           (Line ("end", Queue_ID, To_String (Partition.Name), Source,
                  Target, Reason_Name),
            Job.Record_Seq, False, Job, Ticket);
         if not Await_Durable (Ticket, Job) then
            Status := Transition_IO_Failure;
            return;
         end if;
         Memory_Queues.Release (Memory_Of (Source), Job.Bytes);
         Log_Move (Job, Source, Target);
         Job.State_Value := Target;
         Job.Valid := False;
         Status := Transition_Succeeded;
         if Target = Stabbypossum_Spool_Helpers.V2_Sent then
            --  Sent keeps no file: the receipt is noted here, after the
            --  end is on the disk, as the rename into sent/ noted it.
            Stabbypossum_Delivery_Receipts.Follow
              (Base, Target, Queue_ID, Payload);
         end if;

      elsif Memory_Rule.Is_Memory (Source) then
         --  memory -> folder, through a staging file no worker reads.
         declare
            Staging : constant String := Staging_Path (Queue_ID);
            Target_Path : constant String :=
              Queue_Path (Partition, Target, Queue_ID, Due_Us);
            Mutation : Stabbypossum_FS.Mutation_Status;
            Accepted : Boolean;
            Waits : Natural := 0;
         begin
            Gauges.Doing (Gauge_Of (Source), Gauges.Op_Staging);
            --  A staging file of this id is one no Gone line names (the
            --  start-up removed the rest), so it is nobody's.
            Stabbypossum_FS.Durable_Unlink_Spool_File_Under
              (Base, Staging, Mutation);
            Stabbypossum_FS.Write_Durable_New_Spool_File_Under
              (Base, Staging, Payload, Mutation);
            if Mutation /= Stabbypossum_FS.Mutation_Succeeded then
               --  Nothing is promised yet: the job stays the caller's.
               Log_Memory (True, "staging-not-written",
                           Stabbypossum_FS.Mutation_Status'Image (Mutation),
                           Job, Staging);
               Status := Transition_IO_Failure;
               return;
            end if;
            Gauges.Doing (Gauge_Of (Source), Gauges.Op_Journal_Handoff);
            Journal.Submit
              (Line ("gone", Queue_ID, To_String (Partition.Name), Source,
                     Target, Reason_Name, Due_Us,
                     Target  => Relative (Base, Target_Path),
                     Staging => Relative (Base, Staging)),
               Job.Record_Seq, True, Hand_Off_Wait, Ticket, Accepted);
            if not Accepted then
               --  Still nothing promised: the staging file goes, the job
               --  stays the caller's.
               Log_Memory (True, "journal-full", "hand-off-timeout", Job);
               Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                 (Base, Staging, Mutation);
               Status := Transition_IO_Failure;
               return;
            end if;
            --  Once the line is on the disk the message is in the target,
            --  and a stop leaves it there.  A line refused was never
            --  written: nothing is promised, the staging file goes and the
            --  job stays the caller's.
            if not Await_Durable (Ticket, Job) then
               Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                 (Base, Staging, Mutation);
               Status := Transition_IO_Failure;
               return;
            end if;
            loop
               Gauges.Doing (Gauge_Of (Source), Gauges.Op_Moving);
               Move_File (Partition, Staging, Target, Target_Path, Due_Us, "",
                          Mutation);
               exit when Mutation = Stabbypossum_FS.Mutation_Succeeded;
               if Mutation = Stabbypossum_FS.Target_Exists then
                  --  The folder already has this id: two copies would be
                  --  two states, so the one there stays and this goes.
                  Log_Memory (True, "target-exists", "duplicate-id", Job,
                              Target_Path);
                  Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                    (Base, Staging, Mutation);
                  exit;
               end if;
               --  Every tenth failure said, with how many there were.
               if Waits mod 10 = 0 then
                  Log_Memory (True, "staging-not-renamed",
                              Stabbypossum_FS.Mutation_Status'Image (Mutation),
                              Job,
                              Target_Path & " attempts="
                              & Natural'Image (Waits + 1));
               end if;
               Waits := Waits + 1;
               delay 1.0;
            end loop;
            Journal.Submit
              (Line ("done", Queue_ID, To_String (Partition.Name), Source,
                     Target, Reason_Name),
               Ticket, False, Hand_Off_Wait, Ticket, Accepted);
            if not Accepted then
               --  The rename is done; the start-up finds the staging file
               --  gone and settles the Gone line the same way.
               Log_Memory (True, "journal-full", "done-not-handed", Job);
            end if;
            Memory_Queues.Release (Memory_Of (Source), Job.Bytes);
            Log_Move (Job, Source, Target);
            Job.State_Value := Target;
            Job.Due_Value := Due_Us;
            Job.Payload_Data := To_Unbounded_String (Payload);
            Job.In_Memory := False;
            --  The file is its folder's now, and that folder's worker's:
            --  this worker holds it no longer.
            Job.Valid := False;
            Status := Transition_Succeeded;
            if Reason /= Stabbypossum_Spool_Helpers.V2_Lane_Full then
               Announce (Partition, Target);
               --  The move is done and the message is the folder's: what
               --  a receipt says of it now is the moving job's own I/O,
               --  after the transition, holding nothing of the spool's.
               --  A lane full is no retry: its receipt stays Sending, and
               --  its room is woken by the lane, not by each overflow.
               Stabbypossum_Delivery_Receipts.Follow
                 (Base, Target, Queue_ID, Payload);
            end if;
         end;

      else
         --  folder -> memory, by the folder's worker.
         declare
            Source_Path : constant String :=
              Queue_Path (Partition, Source, Queue_ID, Job.Due_Value);
            Accepted : Boolean;
         begin
            Gauges.Doing (Gauge_Of (Source), Gauges.Op_Moving);
            --  A full target holds this folder's worker on this file: the
            --  folder fills behind it, which is what a full state means,
            --  and nothing is dropped or tried in a loop.  A full lane
            --  holds nobody: the caller hears it and moves on.
            declare
               Granted : Boolean;
            begin
               Reserve_For (Target, Job, Bytes, Granted);
               if not Granted then
                  Status := Transition_Target_Full;
                  return;
               end if;
            end;
            Gauges.Doing (Gauge_Of (Source), Gauges.Op_Journal_Handoff);
            Journal.Submit
              (Line ("enter", Queue_ID, To_String (Partition.Name), Source,
                     Target, Reason_Name, Due_Us, Payload,
                     Source => Relative (Base, Source_Path)),
               0, True, Hand_Off_Wait, Ticket, Accepted);
            if not Accepted then
               Memory_Queues.Release (Memory_Of (Target), Bytes);
               Log_Memory (True, "journal-full", "hand-off-timeout", Job);
               Status := Transition_IO_Failure;
               return;
            end if;
            --  The line names the source file: once it is durable, the
            --  file is not the message any more, and goes before the
            --  message is queued -- so nothing downstream can end it
            --  while its file is still here.
            if not Await_Durable (Ticket, Job) then
               --  Never written: the message is still its folder's.
               Memory_Queues.Release (Memory_Of (Target), Bytes);
               Status := Transition_IO_Failure;
               return;
            end if;
            Unlink_Until_Gone (Source_Path, Job);
            Memory_Queues.Put
              (Memory_Of (Target),
               Element_Of (Partition, Job, Target, Due_Us, Payload, Ticket,
                           Bytes));
            Log_Move (Job, Source, Target);
            Job.State_Value := Target;
            Job.Valid := False;
            Status := Transition_Succeeded;
            --  No receipt: a memory state's receipt says "sending", which
            --  the publication into tmp already wrote, and a move into
            --  memory touches no storage file and no lock of the
            --  filesystem layer.
         end;
      end if;
   end Memory_Move;

   --  Publications turned away or handed over, by kind: counted by the
   --  producers here, said at most once every ten seconds per kind, by
   --  the producer that finds them gone by, with the count since.  No I/O
   --  inside.  The totals are atomic cells for the stats page.
   type Event_Counts is array (Publication_Event) of Natural;
   type Event_Times is array (Publication_Event) of Ada.Calendar.Time;

   protected Publication_Book is
      procedure Count
        (Event : Publication_Event;
         Now   : Ada.Calendar.Time;
         Say   : out Boolean;
         Since : out Natural);
   private
      Counts : Event_Counts := [others => 0];
      Said   : Event_Times := [others => Ada.Calendar.Time_Of (1970, 1, 1)];
   end Publication_Book;

   protected body Publication_Book is
      procedure Count
        (Event : Publication_Event;
         Now   : Ada.Calendar.Time;
         Say   : out Boolean;
         Since : out Natural)
      is
         use type Ada.Calendar.Time;
      begin
         Counts (Event) := Counts (Event) + 1;
         Publication_Totals (Event) := Publication_Totals (Event) + 1;
         Say := Now - Said (Event) >= 10.0;
         Since := Counts (Event);
         if Say then
            Said (Event) := Now;
            Counts (Event) := 0;
         end if;
      end Count;
   end Publication_Book;

   function Publications (Event : Publication_Event) return Natural is
     (Publication_Totals (Event));

   procedure Note_Publication
     (Event    : Publication_Event;
      Queue_ID : String;
      Detail   : String)
   is
      Say : Boolean;
      Since : Natural;
   begin
      Publication_Book.Count (Event, Ada.Calendar.Clock, Say, Since);
      if not Say then
         return;
      end if;
      declare
         Fields : constant String :=
           Stabbypossum_Log.Field ("queue-id", Queue_ID)
           & Stabbypossum_Log.Field ("detail", Detail)
           & Stabbypossum_Log.Field ("since-last-line", Since)
           & Stabbypossum_Log.Field ("retry", "true");
      begin
         case Event is
            when Tmp_Full =>
               Stabbypossum_Log.Warn_XULF
                 (Context => "spool.publish", Event => "tmp-full",
                  Reason => "no-place",
                  File => "src/storage/stabbypossum_spool_io-v2.adb",
                  Line => 21,
                  Site => "xulf-3e7a1c94-2d58-4b06-8f1e-6a9c0d4b7e25",
                  Extra => Fields,
                  Required_Fields => "queue-id,detail,since-last-line,retry");
            when Journal_Unavailable =>
               Stabbypossum_Log.Error_XULF
                 (Context => "spool.publish", Event => "journal-unavailable",
                  Reason => Detail,
                  File => "src/storage/stabbypossum_spool_io-v2.adb",
                  Line => 22,
                  Site => "xulf-9b2d6f40-7a15-4c83-b1e9-4f0a8c2d6b37",
                  Extra => Fields,
                  Required_Fields => "queue-id,detail,since-last-line,retry");
            when Handed_Over =>
               Stabbypossum_Log.Error_XULF
                 (Context => "spool.publish", Event => "budget-run-out",
                  Reason => "handed-to-tmp-worker",
                  File => "src/storage/stabbypossum_spool_io-v2.adb",
                  Line => 23,
                  Site => "xulf-5c8e2a17-4f69-4d30-a7b5-2e1d9c6f0a48",
                  Extra => Fields,
                  Required_Fields => "queue-id,detail,since-last-line,retry");
         end case;
      end;
   end Note_Publication;

   --  The batch of a fan-out job: task-local, never shared.
   type Batch_Item is record
      Partition : Partition_Handle;
      Element   : Memory_Queues.Message;
      Logical   : Unbounded_String;
   end record;
   package Batch_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Batch_Item);
   type Batch_State is record
      Open   : Boolean := False;
      Failed : Boolean := False;
      Began  : Ada.Calendar.Time := Ada.Calendar.Time_Of (1970, 1, 1);
   end record;
   package Task_Batch is new Ada.Task_Attributes (Batch_State, (others => <>));
   type Batch_Access is access Batch_Vectors.Vector;
   package Task_Items is new Ada.Task_Attributes (Batch_Access, null);
   Batch_Limit : constant := 64;

   procedure Flush_Batch is
      use type Ada.Calendar.Time;
      Items : constant Batch_Access := Task_Items.Value;
      State : Batch_State := Task_Batch.Value;
      Result : Journal.Outcome := Journal.Pending_Line;
      Began : constant Ada.Calendar.Time := Ada.Calendar.Clock;
   begin
      if Items = null or else Items.Is_Empty then
         return;
      end if;
      --  One wait for the last line: settled means every one before it
      --  is settled too, each with its own outcome.
      loop
         Journal.Await (Items.Last_Element.Element.Record_Seq, 1.0, Result);
         exit when Result /= Journal.Pending_Line
           or else Ada.Calendar.Clock - Began >= Internal_Budget;
      end loop;
      for Item of Items.all loop
         declare
            Own : Journal.Outcome;
            Partition : Partition_Handle := Item.Partition;
            Element : Memory_Queues.Message := Item.Element;
            Queue_ID : constant String := To_String (Element.Queue_ID);
         begin
            Journal.Await (Element.Record_Seq, 0.0, Own);
            case Own is
               when Journal.Durable_Line =>
                  --  Named before it is queued: nothing can end it first.
                  Register_Logical_Publication
                    (Partition, To_String (Item.Logical),
                     Stabbypossum_Spool_Helpers.V2_Logical_Live, Queue_ID);
                  Memory_Queues.Put (Memory_Queues.Tmp, Element);
                  Stabbypossum_Delivery_Receipts.Follow
                    (To_String (Partition.Base),
                     Stabbypossum_Spool_Helpers.V2_Tmp, Queue_ID,
                     To_String (Element.Payload));
               when Journal.Refused_Line =>
                  Memory_Queues.Release (Memory_Queues.Tmp, Element.Bytes);
                  Register_Logical_Publication
                    (Partition, To_String (Item.Logical),
                     Stabbypossum_Spool_Helpers.V2_Logical_Absent, Queue_ID);
                  Note_Publication (Journal_Unavailable, Queue_ID,
                                    "batch-line-refused");
                  State.Failed := True;
               when Journal.Pending_Line =>
                  Element.Settle_Pending := True;
                  Memory_Queues.Put (Memory_Queues.Tmp, Element);
                  Note_Publication (Handed_Over, Queue_ID, "batch");
            end case;
         end;
      end loop;
      Items.Clear;
      Task_Batch.Set_Value (State);
   end Flush_Batch;

   procedure Begin_Batch is
      Items : Batch_Access := Task_Items.Value;
   begin
      --  A batch an exception left open is settled first: its messages
      --  hold places and have lines, and are queued now.
      Flush_Batch;
      if Items = null then
         Items := new Batch_Vectors.Vector;
         Task_Items.Set_Value (Items);
      end if;
      Items.Clear;
      Task_Batch.Set_Value
        ((Open => True, Failed => False, Began => Ada.Calendar.Clock));
   end Begin_Batch;

   procedure End_Batch (OK : out Boolean) is
   begin
      Flush_Batch;
      OK := not Task_Batch.Value.Failed;
      Task_Batch.Set_Value ((others => <>));
   end End_Batch;

   procedure Settle_Open_Batch is
      Ignored : Boolean;
   begin
      if Task_Batch.Value.Open then
         End_Batch (Ignored);
      end if;
   end Settle_Open_Batch;

   procedure Memory_Publish
     (Partition  : in out Partition_Handle;
      Queue_ID   : String;
      Due_Us     : V2_Timestamp;
      Value      : String;
      Logical_ID : String;
      Job        : out Physical_Job;
      Outcome    : out Publish_Status)
   is
      use type Ada.Calendar.Time;
      Batching : constant Boolean :=
        Task_Batch.Value.Open and then not HTTP_Task.Value;
      HTTP : constant Boolean := HTTP_Task.Value;
      Bytes : constant Long_Long_Integer := Long_Long_Integer (Value'Length);
      Tmp : constant Memory_Queues.Memory_State := Memory_Queues.Tmp;
      Budget : constant Duration :=
        (if HTTP then HTTP_Budget else Internal_Budget);
      Began : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Granted : Boolean := False;
      --  The place is the publisher's until the message is queued or
      --  handed to the batch: an exception before gives it back.
      Holding_Place : Boolean := False;
      Waiting : Boolean := False;
      Accepted : Boolean := False;
      Ticket : Long_Long_Integer := 0;
      Result : Journal.Outcome := Journal.Pending_Line;
      Probe : constant Physical_Job :=
        (Queue_ID => To_Unbounded_String (Queue_ID),
         State_Value => Stabbypossum_Spool_Helpers.V2_Tmp, others => <>);

      procedure Give_Back_Waiter is
      begin
         if Waiting then
            Journal_Waiters.Give_Back;
            Waiting := False;
         end if;
      end Give_Back_Waiter;

      function Element (Pending : Boolean) return Memory_Queues.Message is
        (Queue_ID       => To_Unbounded_String (Queue_ID),
         Partition      => Partition.Name,
         Due_Us         => Long_Long_Integer (Due_Us),
         Payload        => To_Unbounded_String (Value),
         Record_Seq     => Ticket,
         Bytes          => Bytes,
         Settle_Pending => Pending);
   begin
      Job := Empty_Job;
      Outcome := Publication_Busy;

      --  A place in tmp: asked without waiting from HTTP, waited for at
      --  most the internal budget otherwise.
      if HTTP then
         Memory_Queues.Reserve (Tmp, Bytes, 0.0, Granted);
      else
         for Slice in 1 .. Natural (Internal_Budget) loop
            Memory_Queues.Reserve (Tmp, Bytes, 1.0, Granted);
            exit when Granted;
         end loop;
      end if;
      if not Granted then
         Note_Publication (Tmp_Full, Queue_ID,
                           (if HTTP then "http" else "internal"));
         Outcome := Admission_Global_Full;
         return;
      end if;
      Holding_Place := True;

      --  HTTP waits on the journal only when it is moving, and only so
      --  many at once.
      if HTTP then
         if Journal.Busy_For > HTTP_Stuck_After then
            Memory_Queues.Release (Tmp, Bytes);
            Note_Publication (Journal_Unavailable, Queue_ID, "batch-stuck");
            return;
         end if;
         Journal_Waiters.Try_Take (Waiting);
         if not Waiting then
            Memory_Queues.Release (Tmp, Bytes);
            Note_Publication (Journal_Unavailable, Queue_ID,
                              "http-waiters-at-cap");
            return;
         end if;
      end if;

      loop
         Journal.Submit
           (Line ("publish", Queue_ID, To_String (Partition.Name),
                  Stabbypossum_Spool_Helpers.V2_Tmp,
                  Stabbypossum_Spool_Helpers.V2_Tmp, "PUBLISH", Due_Us, Value),
            0, True, (if HTTP then HTTP_Hand_Off_Wait else Hand_Off_Wait),
            Ticket, Accepted);
         exit when Accepted or else HTTP
           or else Ada.Calendar.Clock - Began >= Internal_Budget;
      end loop;
      if not Accepted then
         Give_Back_Waiter;
         Memory_Queues.Release (Tmp, Bytes);
         Note_Publication (Journal_Unavailable, Queue_ID, "hand-off-full");
         return;
      end if;

      if Batching then
         --  Handed; the batch settles it, with the others, in one wait.
         Batch_Vectors.Append
           (Task_Items.Value.all,
            Batch_Item'(Partition => Partition, Element => Element (False),
                        Logical => To_Unbounded_String (Logical_ID)));
         Holding_Place := False;
         Outcome := Publication_Batched;
         Job :=
           (Queue_ID     => To_Unbounded_String (Queue_ID),
            State_Value  => Stabbypossum_Spool_Helpers.V2_Tmp,
            Due_Value    => Due_Us,
            Payload_Data => To_Unbounded_String (Value),
            Valid        => True,
            others       => <>);
         Log_Memory_Publish (Probe);
         if Natural (Task_Items.Value.Length) >= Batch_Limit then
            Flush_Batch;
         end if;
         return;
      end if;

      loop
         Journal.Await (Ticket, Settle_Slice, Result);
         exit when Result /= Journal.Pending_Line
           or else Ada.Calendar.Clock - Began >= Budget;
      end loop;
      Give_Back_Waiter;

      case Result is
         when Journal.Durable_Line =>
            --  Named before it is queued: once queued, tmp's worker and
            --  those after it may end it, and its end takes the marker
            --  away, which a later naming must not find gone.
            Register_Logical_Publication
              (Partition, Logical_ID,
               Stabbypossum_Spool_Helpers.V2_Logical_Live, Queue_ID);
            Memory_Queues.Put (Tmp, Element (False));
            Holding_Place := False;
            Job :=
              (Queue_ID     => To_Unbounded_String (Queue_ID),
               State_Value  => Stabbypossum_Spool_Helpers.V2_Tmp,
               Due_Value    => Due_Us,
               Payload_Data => To_Unbounded_String (Value),
               Valid        => True,
               others       => <>);
            Outcome := Control_Published;
            Log_Memory_Publish (Probe);
            Stabbypossum_Delivery_Receipts.Follow
              (To_String (Partition.Base), Stabbypossum_Spool_Helpers.V2_Tmp,
               Queue_ID, Value);
         when Journal.Refused_Line =>
            --  Never written, so never promised.
            Memory_Queues.Release (Tmp, Bytes);
            Note_Publication (Journal_Unavailable, Queue_ID, "line-refused");
         when Journal.Pending_Line =>
            --  The line may yet be written: the message is the tmp
            --  worker's from now, which waits for it and settles it.
            Memory_Queues.Put (Tmp, Element (True));
            Holding_Place := False;
            Note_Publication (Handed_Over, Queue_ID,
                              (if HTTP then "http" else "internal"));
            Outcome := Publication_Pending;
      end case;
   exception
      when others =>
         Give_Back_Waiter;
         if Holding_Place then
            Memory_Queues.Release (Tmp, Bytes);
         end if;
         raise;
   end Memory_Publish;

   function Settle_Pending (Job : Physical_Job) return Boolean is
     (Job.Valid and then Job.Settle_Pending);

   function Settle (Job : in out Physical_Job) return Boolean is
   begin
      if Await_Durable (Job.Record_Seq, Job) then
         Job.Settle_Pending := False;
         return True;
      end if;
      --  Refused: it was never on the disk, and its producer was told to
      --  try again.  Its place goes; the job is nobody's.
      Memory_Queues.Release (Memory_Of (Job.State_Value), Job.Bytes);
      Log_Memory (True, "publication-refused", "line-not-written", Job);
      Job.Valid := False;
      return False;
   end Settle;

   procedure Take
     (Stage     : V2_Stage;
      Wait      : Duration;
      Partition : out Partition_Handle;
      Job       : out Physical_Job;
      Got       : out Boolean)
   is
      Item : Memory_Queues.Message;
      Opened : Open_Status;
   begin
      Job := Empty_Job;
      Partition :=
        (Base => Null_Unbounded_String, Root => Null_Unbounded_String,
         Name => Null_Unbounded_String, Generation => Null_Unbounded_String,
         Valid => False);
      Got := False;
      if not Uses_Memory (Stage) then
         return;
      end if;
      Memory_Queues.Take (Memory_Of (Stage), Item, Wait, Got);
      if not Got then
         return;
      end if;
      --  Take is the state's own worker's: the gauge is its to write.
      --  Counted once the message is held, so a job that hangs on its
      --  only message still shows work waiting to the watchdog.
      Gauges.Set_Backlog
        (Gauges.Of_State (Stage), Memory_Queues.Places (Memory_Of (Stage)));
      Gauges.Doing (Gauges.Of_State (Stage), Gauges.Op_Working);
      Attach_Partition
        (To_String (Memory_Base), To_String (Item.Partition),
         To_String (Memory_Generation), Partition, Opened);
      Job :=
        (Queue_ID     => Item.Queue_ID,
         State_Value  => Stage,
         Due_Value    => V2_Timestamp (Item.Due_Us),
         Payload_Data => Item.Payload,
         Valid        => True,
         In_Memory    => True,
         Record_Seq   => Item.Record_Seq,
         Bytes        => Item.Bytes,
         Settle_Pending => Item.Settle_Pending);
      if Opened /= Partition_Opened then
         --  Start_Memory admits only valid partition names, so this is a
         --  message no step could name.  It stays held by its worker,
         --  which says so; the journal still has it for the next start.
         Log_Memory (True, "partition-invalid", "not-attachable", Job,
                     To_String (Item.Partition));
      end if;
   end Take;

   ------------------------------------------------------------------------
   --  Start-up.

   type Replayed is record
      Slot      : Memory_Rule.Slot := Memory_Rule.Empty_Slot;
      Partition : Unbounded_String;
      Due_Us    : V2_Timestamp := 0;
      Payload   : Unbounded_String;
      Source    : Unbounded_String;
      Target    : Unbounded_String;
      Staging   : Unbounded_String;
      Seq       : Long_Long_Integer := 0;
   end record;

   package Replayed_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Replayed,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   type Live_Entry is record
      Seq      : Long_Long_Integer;
      Queue_ID : Unbounded_String;
   end record;

   function "<" (Left, Right : Live_Entry) return Boolean is
     (Left.Seq < Right.Seq);

   package Live_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Live_Entry);
   package Live_Sorting is new Live_Vectors.Generic_Sorting;

   procedure Start_Memory
     (Base       : String;
      Generation : String;
      Writer     : out Writer_Start;
      Success    : out Boolean)
   is
      Book : Replayed_Maps.Map;
      Max_Seq : Long_Long_Integer := 0;
      Lines_Read : Natural := 0;
      Refused : Natural := 0;
      Torn : Natural := 0;
      Settled : Boolean := True;

      procedure Refuse (Text : String; Why : String) is
      begin
         Refused := Refused + 1;
         Stabbypossum_Log.Error_XULF
           (Context => "spool.memory", Event => "line-refused",
            Reason => Why,
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 4,
            Site => "xulf-2f9b6d03-8e4c-4a71-b0d5-6c3e1a7f9b28",
            Extra => Stabbypossum_Log.Field
              ("line", Text (Text'First .. Text'First
                             + Natural'Min (Text'Length, 200) - 1))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "line,retry");
      end Refuse;

      procedure Visit (Text : String; Complete : Boolean) is
         Value : Stabbypossum_JSON.Value;
      begin
         Lines_Read := Lines_Read + 1;
         if not Complete then
            --  Cut by a stop while it was written: never confirmed.
            Torn := Torn + 1;
            return;
         end if;
         Value := Stabbypossum_JSON.Read (Text);
         declare
            Kind : constant String := Stabbypossum_JSON.String_Field (Value, "k");
            Queue_ID : constant String := Stabbypossum_JSON.String_Field (Value, "m");
            Seq : constant Long_Long_Integer :=
              Long_Long_Integer (Stabbypossum_JSON.Integer_64_Field (Value, "s"));
            From_Found, To_Found : Boolean;
            From : constant V2_State := State_Of_Name
              (Stabbypossum_JSON.String_Field (Value, "fr"), From_Found);
            To : constant V2_State := State_Of_Name
              (Stabbypossum_JSON.String_Field (Value, "st"), To_Found);
            Line_Kind : Memory_Rule.Line_Kind;
            Reason : V2_Reason := Stabbypossum_Spool_Helpers.V2_Invalid;
            Current : Replayed;
            Accepted : Boolean;
            Partition : constant String :=
              Stabbypossum_JSON.String_Field (Value, "pt");
         begin
            if Seq > Max_Seq then
               Max_Seq := Seq;
            end if;
            if Kind = "enter" then
               Line_Kind := Memory_Rule.Enter_Line;
            elsif Kind = "move" then
               Line_Kind := Memory_Rule.Move_Line;
            elsif Kind = "checkpoint" then
               Line_Kind := Memory_Rule.Checkpoint_Line;
            elsif Kind = "rewrite" then
               Line_Kind := Memory_Rule.Rewrite_Line;
            elsif Kind = "gone" then
               Line_Kind := Memory_Rule.Gone_Line;
            elsif Kind = "end" then
               Line_Kind := Memory_Rule.End_Line;
            elsif Kind = "done" then
               Line_Kind := Memory_Rule.Done_Line;
            elsif Kind = "publish" then
               Line_Kind := Memory_Rule.Publish_Line;
            else
               Refuse (Text, "unknown-kind");
               return;
            end if;
            if not From_Found or else not To_Found
              or else not Stabbypossum_Spool_Helpers.Valid_V2_Queue_ID (Queue_ID)
              or else not Stabbypossum_Spool_Helpers.Valid_V2_Partition (Partition)
            then
               Refuse (Text, "malformed");
               return;
            end if;
            begin
               Reason := V2_Reason'Value
                 (Stabbypossum_JSON.String_Field (Value, "rs"));
            exception
               when Constraint_Error =>
                  if Line_Kind not in Memory_Rule.Checkpoint_Line
                                    | Memory_Rule.Rewrite_Line
                                    | Memory_Rule.Done_Line
                                    | Memory_Rule.Publish_Line
                  then
                     Refuse (Text, "unknown-reason");
                     return;
                  end if;
            end;
            if Book.Contains (Queue_ID) then
               Current := Book.Element (Queue_ID);
            end if;
            Memory_Rule.Step
              (Current.Slot,
               (Kind => Line_Kind, From => From, To => To, Reason => Reason),
               Accepted);
            if not Accepted then
               Refuse (Text, "table-forbids");
               return;
            end if;
            Current.Partition := To_Unbounded_String (Partition);
            Current.Seq := Seq;
            case Line_Kind is
               when Memory_Rule.Enter_Line | Memory_Rule.Move_Line
                  | Memory_Rule.Checkpoint_Line | Memory_Rule.Rewrite_Line
                  | Memory_Rule.Publish_Line =>
                  Current.Payload := To_Unbounded_String
                    (Stabbypossum_JSON.String_Field (Value, "c"));
                  Current.Due_Us := V2_Timestamp
                    (Stabbypossum_JSON.Integer_64_Field (Value, "due"));
                  Current.Source := To_Unbounded_String
                    (Stabbypossum_JSON.String_Field (Value, "src"));
                  Current.Target := Null_Unbounded_String;
                  Current.Staging := Null_Unbounded_String;
               when Memory_Rule.Gone_Line =>
                  Current.Payload := Null_Unbounded_String;
                  Current.Source := Null_Unbounded_String;
                  Current.Target := To_Unbounded_String
                    (Stabbypossum_JSON.String_Field (Value, "tg"));
                  Current.Staging := To_Unbounded_String
                    (Stabbypossum_JSON.String_Field (Value, "sg"));
               when Memory_Rule.End_Line | Memory_Rule.Done_Line =>
                  null;
            end case;
            --  Kept when ended too: a line that comes after an end is not
            --  one about a message that was never seen.
            if Current.Slot.Where = Memory_Rule.Absent then
               Current.Payload := Null_Unbounded_String;
            end if;
            Book.Include (Queue_ID, Current);
         end;
      exception
         when others =>
            Refuse (Text, "unreadable");
      end Visit;

      Last_Segment : Natural;
      Read_OK : Boolean;
      Live : Live_Vectors.Vector;
      Lines : Journal.Line_Vectors.Vector;
      Segment : Positive;
      Written : Boolean;
      Over_Capacity : Natural := 0;
   begin
      Writer := (others => <>);
      Success := False;
      Active := False;
      Memory_Base := To_Unbounded_String (Base);
      Memory_Generation := To_Unbounded_String (Generation);
      Ada.Directories.Create_Path (Journal.Staging_Directory (Base));
      Journal.Read_All (Base, Visit'Access, Last_Segment, Read_OK);
      if not Read_OK then
         return;
      end if;

      --  Settle what a stop cut in half.
      for Cursor in Book.Iterate loop
         declare
            Item : constant Replayed := Replayed_Maps.Element (Cursor);
            Queue_ID : constant String := Replayed_Maps.Key (Cursor);
            Mutation : Stabbypossum_FS.Mutation_Status;
         begin
            --  The proof's two predicates: queued in a memory state, or a
            --  file in a state's folder (its staging file renamed in).
            if Memory_Rule.In_Queue (Item.Slot, Item.Slot.State) then
                  if Length (Item.Source) > 0 then
                     --  Entered memory from this file: the file goes.
                     Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                       (Base, Absolute (Base, To_String (Item.Source)),
                        Mutation);
                     if Mutation not in Stabbypossum_FS.Mutation_Succeeded
                                      | Stabbypossum_FS.Source_Missing
                     then
                        Settled := False;
                     elsif Mutation = Stabbypossum_FS.Mutation_Succeeded then
                        Stabbypossum_Log.Info_XULF
                          (Context => "spool.memory", Event => "settled",
                           Reason => "source-removed-after-enter",
                           File => "src/storage/stabbypossum_spool_io-v2.adb",
                           Line => 5,
                           Site => "xulf-8c3e5a71-0d2f-4b96-a4e8-3f1b7c9d0e52",
                           Extra => Stabbypossum_Log.Field ("queue-id", Queue_ID)
                             & Stabbypossum_Log.Field
                               ("path", To_String (Item.Source))
                             & Stabbypossum_Log.Field ("retry", "false"),
                           Required_Fields => "queue-id,path,retry");
                     end if;
                  end if;
                  Live.Append
                    (Live_Entry'(Seq => Item.Seq,
                      Queue_ID => To_Unbounded_String (Queue_ID)));
            elsif Memory_Rule.In_Folder (Item.Slot, Item.Slot.State) then
                  declare
                     Staging : constant String :=
                       Absolute (Base, To_String (Item.Staging));
                     Target_Path : constant String :=
                       Absolute (Base, To_String (Item.Target));
                  begin
                     if Stabbypossum_FS.Probe_Path_Under (Base, Staging) =
                       Stabbypossum_FS.Probe_Present
                     then
                        if not Ensure_Directory
                          (Base, Ada.Directories.Containing_Directory
                                   (Target_Path))
                        then
                           Settled := False;
                        else
                           Stabbypossum_FS.Durable_Move_Spool_File_Under
                             (Base, Staging, Target_Path, Generation, "",
                              Mutation);
                           if Mutation = Stabbypossum_FS.Target_Exists then
                              Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                                (Base, Staging, Mutation);
                           end if;
                           if Mutation /= Stabbypossum_FS.Mutation_Succeeded
                           then
                              Settled := False;
                           else
                              Stabbypossum_Log.Info_XULF
                                (Context => "spool.memory", Event => "settled",
                                 Reason => "staging-renamed-after-gone",
                                 File =>
                                   "src/storage/stabbypossum_spool_io-v2.adb",
                                 Line => 6,
                                 Site =>
                                   "xulf-1a7d9e40-6b3c-4f25-8e91-c0d4b2a6f873",
                                 Extra =>
                                   Stabbypossum_Log.Field ("queue-id", Queue_ID)
                                   & Stabbypossum_Log.Field
                                     ("path", Target_Path)
                                   & Stabbypossum_Log.Field ("retry", "false"),
                                 Required_Fields => "queue-id,path,retry");
                           end if;
                        end if;
                     end if;
                  end;
            end if;
         end;
      end loop;

      --  A staging file no Gone line names was never promised.
      declare
         procedure Sweep
           (Path : String;
            Name : String;
            Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
         is
            Mutation : Stabbypossum_FS.Mutation_Status;
            Queue_ID : constant String :=
              (if Name'Length > 5
                  and then Name (Name'Last - 4 .. Name'Last) = ".json"
               then Name (Name'First .. Name'Last - 5) else "");
         begin
            if Kind /= Stabbypossum_FS_Helpers.Entry_Ordinary_File then
               return;
            end if;
            if Queue_ID /= "" and then Book.Contains (Queue_ID)
              and then Book.Element (Queue_ID).Slot.Where =
                Memory_Rule.Leaving
            then
               --  Settled above, or not settled and the start fails.
               return;
            end if;
            Stabbypossum_FS.Durable_Unlink_Spool_File_Under
              (Base, Path, Mutation);
            if Mutation not in Stabbypossum_FS.Mutation_Succeeded
                             | Stabbypossum_FS.Source_Missing
            then
               Settled := False;
            end if;
         end Sweep;
      begin
         if not Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Journal.Staging_Directory (Base), Sweep'Access)
         then
            Settled := False;
         end if;
      end;

      if not Settled then
         Stabbypossum_Log.Error_XULF
           (Context => "spool.memory", Event => "start-failed",
            Reason => "moves-not-settled",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 7,
            Site => "xulf-4e0b8c26-9a5d-4f13-b7c2-8d6e1f3a0b94",
            Extra => Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "retry");
         return;
      end if;

      --  Logical markers are not swept here: telling a stale one from a
      --  live one means looking for its message in every folder and
      --  minute bucket, thousands of metadata calls per marker on NFS,
      --  and the spool would wait hours to start.  A marker left by a
      --  stop between a message's end and the marker's removal refuses a
      --  duplicate of a message that ended: the safe side.

      --  The live messages, in the order their records were written, as
      --  one new segment.
      Live_Sorting.Sort (Live);
      for Item of Live loop
         declare
            R : constant Replayed := Book.Element (To_String (Item.Queue_ID));
         begin
            Lines.Append
              (Line ("checkpoint", To_String (Item.Queue_ID),
                     To_String (R.Partition), R.Slot.State, R.Slot.State,
                     "CHECKPOINT", R.Due_Us, To_String (R.Payload)));
         end;
      end loop;
      Journal.Write_Checkpoint
        (Base, Last_Segment, Max_Seq + 1, Lines, Segment, Written);
      if not Written then
         return;
      end if;

      --  No queue can be asked for more than its ring holds: the replay
      --  counts first, and a state over its ring -- which no release can
      --  have written -- fails the start before anything is queued,
      --  rather than an Enqueue that would wait for ever.
      declare
         type Live_Counts is array (Memory_Queues.Memory_State) of Natural;
         Counts : Live_Counts := [others => 0];
      begin
         for Item of Live loop
            declare
               R : constant Replayed :=
                 Book.Element (To_String (Item.Queue_ID));
               Q : constant Memory_Queues.Memory_State :=
                 Memory_Of (R.Slot.State);
            begin
               Counts (Q) := Counts (Q) + 1;
            end;
         end loop;
         for Q in Memory_Queues.Memory_State loop
            if Counts (Q) > Memory_Queues.Ring_Capacity (Q) then
               Stabbypossum_Log.Error_XULF
                 (Context => "spool.memory", Event => "start-failed",
                  Reason => "more-live-messages-than-the-ring",
                  File => "src/storage/stabbypossum_spool_io-v2.adb",
                  Line => 25,
                  Site => "xulf-7f3b9e15-0c62-4a48-b8d1-5e2a6c9f4b70",
                  Extra => Stabbypossum_Log.Field
                      ("state", Memory_Queues.Memory_State'Image (Q))
                    & Stabbypossum_Log.Field ("live", Counts (Q))
                    & Stabbypossum_Log.Field
                      ("ring", Memory_Queues.Ring_Capacity (Q))
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "state,live,ring,retry");
               return;
            elsif Counts (Q) > Memory_Queues.Max_Messages (Q) then
               Over_Capacity := Over_Capacity + Counts (Q)
                 - Memory_Queues.Max_Messages (Q);
            end if;
         end loop;
      end;

      --  Into their queues, each on its place, numbered as the
      --  checkpoint numbered them.  A state the journal holds more of
      --  than its places takes places past its limit, and refuses new
      --  ones until it is back under: every message is queued.
      declare
         Ticket : Long_Long_Integer := Max_Seq + 1;
      begin
         for Item of Live loop
            declare
               R : constant Replayed :=
                 Book.Element (To_String (Item.Queue_ID));
               Bytes : constant Long_Long_Integer :=
                 Long_Long_Integer (Length (R.Payload));
               Granted : Boolean;
            begin
               Memory_Queues.Reserve
                 (Memory_Of (R.Slot.State), Bytes, 0.0, Granted);
               if not Granted then
                  Memory_Queues.Reserve_Over_Limit
                    (Memory_Of (R.Slot.State), Bytes);
               end if;
               Memory_Queues.Put
                 (Memory_Of (R.Slot.State),
                  (Queue_ID   => Item.Queue_ID,
                   Partition  => R.Partition,
                   Due_Us     => Long_Long_Integer (R.Due_Us),
                   Payload    => R.Payload,
                   Record_Seq => Ticket,
                   Bytes      => Bytes,
                   Settle_Pending => False));
               Ticket := Ticket + 1;
            end;
         end loop;
      end;

      Writer :=
        (Segment  => Segment,
         First    => Max_Seq + 1,
         Next_Seq => Max_Seq + 1 + Long_Long_Integer (Lines.Length),
         Holding  => Natural (Lines.Length));
      Active := True;
      Success := True;
      Stabbypossum_Log.Info_XULF
        (Context => "spool.memory", Event => "started",
         Reason => "journal-replayed",
         File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 8,
         Site => "xulf-6f2a8d15-3c9e-4b70-a1d6-5e8b0c4f2a37",
         Extra => Stabbypossum_Log.Field ("lines", Lines_Read)
           & Stabbypossum_Log.Field ("live", Natural (Lines.Length))
           & Stabbypossum_Log.Field ("refused", Refused)
           & Stabbypossum_Log.Field ("torn", Torn)
           & Stabbypossum_Log.Field ("segment", Segment)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "lines,live,refused,torn,segment,retry");
      if Over_Capacity > 0 then
         Stabbypossum_Log.Warn_XULF
           (Context => "spool.memory", Event => "replay-over-limit",
            Reason => "more-live-messages-than-places",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 9,
            Site => "xulf-9d5c1b38-7e2a-4f06-b8c3-0a6f4e2d1c79",
            Extra => Stabbypossum_Log.Field ("over-limit", Over_Capacity)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "over-limit,retry");
      end if;
   exception
      when Error : others =>
         Active := False;
         Success := False;
         Stabbypossum_Log.Error_XULF
           (Context => "spool.memory", Event => "start-failed",
            Reason => Ada.Exceptions.Exception_Name (Error),
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 10,
            Site => "xulf-3b6e9f20-1d4c-4a87-9e53-b7a0c2d8f461",
            Extra => Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "retry");
   end Start_Memory;

   ------------------------------------------------------------------------
   --  Legacy folders of the memory states, drained by their own worker.

   procedure Drain_Legacy
     (Cursor : in out Legacy_Cursor;
      Stage  : V2_Stage;
      Budget : Positive;
      Moved  : out Natural;
      Done   : out Boolean)
   is
      Base : constant String := To_String (Memory_Base);

      procedure List is
         Root : constant String := Join (Base, "spool");

         procedure Partition_Entry
           (Path : String;
            Name : String;
            Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
         is
            Folder : constant String := Join (Path, State_Name (Stage));

            procedure Control
              (File_Path : String;
               File_Name : String;
               File_Kind : Stabbypossum_FS.Filesystem_Entry_Kind) is
            begin
               if File_Kind = Stabbypossum_FS_Helpers.Entry_Ordinary_File
                 and then Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name
                   (File_Name)
               then
                  Cursor.Paths.Append (File_Path);
                  Cursor.Partitions.Append (Name);
               end if;
            end Control;

            procedure Shard
              (Shard_Path : String;
               Shard_Name : String;
               Shard_Kind : Stabbypossum_FS.Filesystem_Entry_Kind) is
            begin
               if Shard_Kind = Stabbypossum_FS_Helpers.Entry_Directory
                 and then Stabbypossum_Spool_Helpers.Valid_V2_Shard_Name
                   (Shard_Name)
                 and then not Stabbypossum_FS.Scan_Immediate_Entries_Under
                   (Shard_Path, Control'Access)
               then
                  Log_Memory (True, "legacy-list-failed", "shard", Empty_Job,
                              Shard_Path);
               end if;
            end Shard;
         begin
            if Kind = Stabbypossum_FS_Helpers.Entry_Directory
              and then Stabbypossum_Spool_Helpers.Valid_V2_Partition (Name)
              and then Ada.Directories.Exists (Folder)
              and then not Stabbypossum_FS.Scan_Immediate_Entries_Under
                (Folder, Shard'Access)
            then
               Log_Memory (True, "legacy-list-failed", "folder", Empty_Job,
                           Folder);
            end if;
         end Partition_Entry;
      begin
         Gauges.Doing (Gauges.Of_State (Stage), Gauges.Op_Listing);
         if Ada.Directories.Exists (Root)
           and then not Stabbypossum_FS.Scan_Immediate_Entries_Under
             (Root, Partition_Entry'Access)
         then
            Log_Memory (True, "legacy-list-failed", "spool-root", Empty_Job,
                        Root);
         end if;
         Cursor.Listed := True;
         if not Cursor.Paths.Is_Empty then
            Stabbypossum_Log.Info_XULF
              (Context => "spool.memory", Event => "legacy-found",
               Reason => "folder-controls-of-a-memory-state",
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 11,
               Site => "xulf-0c8a4f62-5e1b-4d93-a7f0-2b9e6c3d1a48",
               Extra => Stabbypossum_Log.Field ("state", State_Name (Stage))
                 & Stabbypossum_Log.Field
                   ("controls", Natural (Cursor.Paths.Length))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "state,controls,retry");
         end if;
      end List;

      type Taken_Item is record
         Path      : Unbounded_String;
         Message   : Memory_Queues.Message;
      end record;
      package Taken_Vectors is new Ada.Containers.Vectors
        (Index_Type => Positive, Element_Type => Taken_Item);
      Batch : Taken_Vectors.Vector;
      Last_Ticket : Long_Long_Integer := 0;
      Batch_Start : Positive := 1;
   begin
      Moved := 0;
      Done := True;
      if not Uses_Memory (Stage) then
         return;
      end if;
      if not Cursor.Listed then
         List;
      end if;
      Gauges.Doing (Gauges.Of_State (Stage), Gauges.Op_Migrating_Legacy);
      Batch_Start := Cursor.Next;
      while Cursor.Next <= Natural (Cursor.Paths.Length)
        and then Natural (Batch.Length) < Budget
      loop
         declare
            Path : constant String := Cursor.Paths (Cursor.Next);
            Partition : constant String := Cursor.Partitions (Cursor.Next);
            Name : constant String := Ada.Directories.Simple_Name (Path);
            Queue_ID : constant String := Name (Name'First .. Name'First + 19);
            Value : Unbounded_String;
            Read_Status : Stabbypossum_FS.Bounded_Read_Status;
            Granted : Boolean;
            Ticket : Long_Long_Integer;
            Accepted : Boolean;
            Probe : constant Physical_Job :=
              (Queue_ID => To_Unbounded_String (Queue_ID),
               State_Value => Stage, others => <>);
         begin
            Stabbypossum_FS.Read_Exact_File_Under
              (Base, Path,
               Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes,
               Value, Read_Status);
            if Read_Status = Stabbypossum_FS.Read_Not_Found then
               Cursor.Next := Cursor.Next + 1;
            elsif Read_Status /= Stabbypossum_FS.Read_Succeeded then
               --  Left in its folder; the next start lists it again.
               Log_Memory (True, "legacy-not-read",
                           Stabbypossum_FS.Bounded_Read_Status'Image
                             (Read_Status), Probe, Path);
               Cursor.Next := Cursor.Next + 1;
            else
               Memory_Queues.Reserve
                 (Memory_Of (Stage), Long_Long_Integer (Length (Value)), 0.0,
                  Granted);
               exit when not Granted;
               Journal.Submit
                 (Line ("checkpoint", Queue_ID, Partition, Stage, Stage,
                        "LEGACY", 0, To_String (Value),
                        Source => Relative (Base, Path)),
                  0, True, Hand_Off_Wait, Ticket, Accepted);
               if not Accepted then
                  Memory_Queues.Release
                    (Memory_Of (Stage), Long_Long_Integer (Length (Value)));
                  Log_Memory (True, "journal-full", "hand-off-timeout", Probe);
                  exit;
               end if;
               Last_Ticket := Ticket;
               Batch.Append
                 (Taken_Item'(Path => To_Unbounded_String (Path),
                   Message =>
                     (Queue_ID   => To_Unbounded_String (Queue_ID),
                      Partition  => To_Unbounded_String (Partition),
                      Due_Us     => 0,
                      Payload    => Value,
                      Record_Seq => Ticket,
                      Bytes      => Long_Long_Integer (Length (Value)),
                      Settle_Pending => False)));
               Cursor.Next := Cursor.Next + 1;
            end if;
         end;
      end loop;
      if not Batch.Is_Empty then
         --  One wait for the batch: the last line durable means all are.
         --  Refused, none is written: the files stay, the places go back,
         --  and the next turn takes the batch again.
         if not Await_Durable
           (Last_Ticket,
            (Queue_ID => Batch.Last_Element.Message.Queue_ID,
             State_Value => Stage, others => <>))
         then
            for Item of Batch loop
               Memory_Queues.Release (Memory_Of (Stage), Item.Message.Bytes);
            end loop;
            Cursor.Next := Batch_Start;
            Done := False;
            return;
         end if;
         for Item of Batch loop
            Unlink_Until_Gone
              (To_String (Item.Path),
               (Queue_ID => Item.Message.Queue_ID, State_Value => Stage,
                others => <>));
            Memory_Queues.Put (Memory_Of (Stage), Item.Message);
            Moved := Moved + 1;
         end loop;
      end if;
      Done := Cursor.Next > Natural (Cursor.Paths.Length);
      if Done and then not Cursor.Paths.Is_Empty and then Moved > 0 then
         Stabbypossum_Log.Info_XULF
           (Context => "spool.memory", Event => "legacy-drained",
            Reason => "folder-controls-of-a-memory-state",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 12,
            Site => "xulf-5d9e3b07-2a6f-4c18-b4e2-7f1c0a8d3e65",
            Extra => Stabbypossum_Log.Field ("state", State_Name (Stage))
              & Stabbypossum_Log.Field
                ("controls", Natural (Cursor.Paths.Length))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "state,controls,retry");
      end if;
   end Drain_Legacy;

   procedure Abandon
     (Partition : Partition_Handle;
      Job       : in out Physical_Job)
   is
   begin
      --  A folder's control never left its folder, and the folder's next
      --  pass reads it again.  A memory state's message goes back into
      --  its queue on the place it still holds.
      if Job.Valid and then Job.In_Memory and then Uses_Memory (Job.State_Value)
      then
         Memory_Queues.Put
           (Memory_Of (Job.State_Value),
            (Queue_ID   => Job.Queue_ID,
             Partition  => Partition.Name,
             Due_Us     => Long_Long_Integer (Job.Due_Value),
             Payload    => Job.Payload_Data,
             Record_Seq => Job.Record_Seq,
             Bytes      => Job.Bytes,
             Settle_Pending => Job.Settle_Pending));
      end if;
      Job.Valid := False;
   exception
      when others =>
         Job.Valid := False;
   end Abandon;

   --  The folder is the queue.  Each folder has one thread, so what is
   --  in it is that thread's alone: it lists the folder, oldest id first,
   --  and takes the first control that is due.  Nothing about the spool
   --  is kept in memory to drift away from the disk -- the operating
   --  system already caches the directory.
   --  One listing of a folder: the first control a worker may take is
   --  claimed (Visit null), or every one is handed to Visit in turn.
   procedure Claim_Or_Walk
     (Partition   : in out Partition_Handle;
      Stage       : V2_Stage;
      Now_Us      : V2_Timestamp;
      Visit       : access procedure
        (Job : in out Physical_Job; Stop : out Boolean);
      Status      : out Claim_Status;
      Job         : out Physical_Job;
      Next_Due_Us : out V2_Timestamp;
      Listed_All  : out Boolean)
   is
      package Path_Maps is new Ada.Containers.Indefinite_Ordered_Maps
        (Key_Type => String, Element_Type => String);
      Controls : Path_Maps.Map;
      Root : constant String := State_Root (Partition, Stage);
      Base : constant String := To_String (Partition.Base);
      Minute : constant Boolean :=
        Stabbypossum_Spool_Helpers.V2_State_Uses_Minute_Bucket (Stage);
      Month : constant Boolean :=
        Stabbypossum_Spool_Helpers.V2_State_Uses_Month_Bucket (Stage);
      Now_Bucket : constant String :=
        (if Minute then Minute_Bucket (Now_Us)
         elsif Month then Month_Bucket (Now_Us) else "");
      Complete : Boolean := True;

      --  The earliest hour seen that has not come yet.
      procedure Note_Due (Due : V2_Timestamp) is
      begin
         if Due > Now_Us and then (Next_Due_Us = 0 or else Due < Next_Due_Us)
         then
            Next_Due_Us := Due;
         end if;
      end Note_Due;

      procedure Add_Control
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind) is
      begin
         if Kind = Stabbypossum_FS_Helpers.Entry_Ordinary_File
           and then Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name (Name)
         then
            Controls.Include
              (Name (Name'First .. Name'First + 19), Path);
         end if;
      end Add_Control;

      procedure Add_Shard
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind) is
      begin
         if Kind = Stabbypossum_FS_Helpers.Entry_Directory
           and then Stabbypossum_Spool_Helpers.Valid_V2_Shard_Name (Name)
           and then not Stabbypossum_FS.Scan_Immediate_Entries_Under
             (Path, Add_Control'Access)
         then
            Complete := False;
         end if;
      end Add_Shard;

      --  A minute bucket emptied two minutes ago or more is taken away:
      --  nothing is moved into a minute gone by, and each one left was
      --  listed again, with its sixteen shards, every time this folder
      --  was.  An rmdir takes only an empty directory, so a control that
      --  did arrive keeps its bucket.
      Gone_By : constant String :=
        (if Minute and then Now_Us > 120_000_000
         then Minute_Bucket (Now_Us - 120_000_000) else "");

      procedure Remove_Empty_Bucket (Path : String) is
         Mutation : Stabbypossum_FS.Mutation_Status;

         procedure Remove (Directory : String) is
         begin
            Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
              (Base, Directory, Mutation);
            if Mutation not in Stabbypossum_FS.Mutation_Succeeded
              | Stabbypossum_FS.Source_Missing
              | Stabbypossum_FS.Directory_Not_Empty
            then
               Stabbypossum_Log.Warn_XULF
                 (Context => "spool-v2.io", Event => "bucket-not-removed",
                  Reason => Stabbypossum_FS.Mutation_Status'Image (Mutation),
                  File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
                  Site => "xulf-6c2e9a14-3b7d-4f58-a1e0-9d4b7c2f8e36",
                  Extra => Stabbypossum_Log.Field ("folder", Directory)
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "folder,retry");
            end if;
         end Remove;
      begin
         for Shard of String'("0123456789ABCDEF") loop
            Remove (Join (Path, [Shard]));
         end loop;
         Remove (Path);
      end Remove_Empty_Bucket;

      --  A bucket names the minute or month its controls fall due, so a
      --  later one holds nothing that is due yet.
      procedure Add_Bucket
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Found_Before : constant Ada.Containers.Count_Type := Controls.Length;
         Was_Complete : constant Boolean := Complete;
      begin
         if Kind = Stabbypossum_FS_Helpers.Entry_Directory
           and then Minute
           and then Name'Length = Now_Bucket'Length
           and then Name > Now_Bucket
         then
            --  Not listed: what it holds is due when its minute begins.
            Note_Due (Minute_Bucket_Start (Name));
         end if;
         if Kind = Stabbypossum_FS_Helpers.Entry_Directory
           and then Name'Length = Now_Bucket'Length
           and then Name <= Now_Bucket
         then
            Complete := True;
            if not Stabbypossum_FS.Scan_Immediate_Entries_Under
              (Path, Add_Shard'Access)
            then
               Complete := False;
            elsif Complete
              and then Gone_By /= ""
              and then Name < Gone_By
              and then Controls.Length = Found_Before
            then
               Remove_Empty_Bucket (Path);
            end if;
            Complete := Was_Complete and then Complete;
         end if;
      end Add_Bucket;

      --  A payload no step can name -- it does not decode, or it is not
      --  where its due date puts it -- would sit in its folder forever.
      --  The folder's own thread, which is this one, stops it: one move
      --  to terminal, where it is kept to be read.
      procedure Stop (Queue_ID, Path, Decode_Status : String) is
         Mutation : Stabbypossum_FS.Mutation_Status :=
           Stabbypossum_FS.IO_Failure;
      begin
         if Stabbypossum_Spool_Helpers.V2_Transition_Allowed
             (Stage, Stabbypossum_Spool_Helpers.V2_Terminal,
              Stabbypossum_Spool_Helpers.V2_Invalid)
         then
            Move_File
              (Partition, Path, Stabbypossum_Spool_Helpers.V2_Terminal,
               Queue_Path (Partition, Stabbypossum_Spool_Helpers.V2_Terminal,
                           Queue_ID, Now_Us),
               Now_Us, "", Mutation);
         end if;
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.io", Event => "claim-decode-failed",
            Reason => "payload-not-nameable",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-6e8d1b27-3f4a-4c59-a0e2-d7b9c1f38a64",
            Extra => Stabbypossum_Log.Field ("queue-id", Queue_ID)
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("decode-status", Decode_Status)
              & Stabbypossum_Log.Field ("to-state", "terminal")
              & Stabbypossum_Log.Field
                ("moved", Stabbypossum_FS.Mutation_Status'Image (Mutation))
              & Stabbypossum_Log.Field
                ("retry",
                 (if Mutation = Stabbypossum_FS.Mutation_Succeeded
                  then "false" else "true")),
            Required_Fields => "queue-id,path,decode-status,to-state,moved,retry");
      end Stop;

      Listed : Boolean;
      Visit_Stop : Boolean := False;
   begin
      Job := Empty_Job;
      Next_Due_Us := 0;
      Listed_All := False;
      if not Partition.Valid then
         Status := Claim_IO_Failure;
         return;
      end if;
      --  A memory state is not a folder while the server runs: its worker
      --  takes from its queue, and nothing lists its folder.
      if Uses_Memory (Stage) then
         Status := No_Eligible_Control;
         return;
      end if;
      Gauges.Doing (Gauges.Of_State (Stage), Gauges.Op_Listing);
      Stabbypossum_Fault_Hang.Hang (Stabbypossum_Fault_Hang.List, Root);
      if not Ada.Directories.Exists (Root) then
         Status := No_Eligible_Control;
         return;
      end if;
      Listed := Stabbypossum_FS.Scan_Immediate_Entries_Under
        (Root, (if Minute or else Month then Add_Bucket'Access
                else Add_Shard'Access));
      Listed_All := Listed and then Complete;
      if not Listed or else not Complete then
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.io", Event => "folder-list-failed",
            Reason => "spool-folder-not-fully-listed",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-2c6f0a91-5e3b-4d87-b1a4-9f0e7d6c5b32",
            Extra => Stabbypossum_Log.Field ("partition", Scheduler_Key (Partition))
              & Stabbypossum_Log.Field ("folder", Root)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "partition,folder,retry");
      end if;
      Gauges.Set_Backlog (Gauges.Of_State (Stage), Natural (Controls.Length));
      Gauges.Doing (Gauges.Of_State (Stage), Gauges.Op_Reading);

      for Cursor in Controls.Iterate loop
         declare
            Queue_ID : constant String := Path_Maps.Key (Cursor);
            Path : constant String := Path_Maps.Element (Cursor);
            Read_Value : Unbounded_String;
            Read_Status : Stabbypossum_FS.Bounded_Read_Status;
            Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
            Decoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
            Due : V2_Timestamp := 0;
            Readable : Boolean := True;
         begin
            Stabbypossum_FS.Read_Exact_File_Under
              (Base, Path,
               Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes,
               Read_Value, Read_Status);
            if Read_Status /= Stabbypossum_FS.Read_Succeeded then
               Readable := False;
               Stabbypossum_Log.Error_XULF
                 (Context => "spool-v2.io", Event => "claim-read-failed",
                  Reason => Stabbypossum_FS.Bounded_Read_Status'Image (Read_Status),
                  File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
                  Site => "xulf-a83c5e14-2b7d-4e09-9f6a-c1d2e3f40b57",
                  Extra => Stabbypossum_Log.Field ("partition", Scheduler_Key (Partition))
                    & Stabbypossum_Log.Field ("queue-id", Queue_ID)
                    & Stabbypossum_Log.Field ("stage", V2_Stage'Image (Stage))
                    & Stabbypossum_Log.Field ("path", Path)
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "partition,queue-id,stage,path,retry");
            else
               Stabbypossum_Spool_Envelope.V2.Decode
                 (To_String (Read_Value), Stage, Queue_ID, Envelope, Decoded);
               if Decoded = Stabbypossum_Spool_Envelope.V2.Envelope_OK then
                  Due := Stabbypossum_Spool_Envelope.V2.Due_Us (Envelope);
               elsif Minute or else Month then
                  --  Its path is its due bucket, and without the due no
                  --  step could name it.
                  Readable := False;
               end if;
               --  A minute bucket is the hour the payload waits for, and part
               --  of its state: a step that sets a new hour moves the file to
               --  that minute and leaves the envelope as it was.  The bucket
               --  says when it is due, not the envelope.
               if Readable and then Minute
                 and then Queue_Path (Partition, Stage, Queue_ID, Due) /= Path
               then
                  Due := Minute_Bucket_Start
                    (Ada.Directories.Simple_Name
                       (Ada.Directories.Containing_Directory
                          (Ada.Directories.Containing_Directory (Path))));
               end if;
               --  The control's path must be the one its due names, or no
               --  step could find it again.
               if Readable and then Queue_Path (Partition, Stage, Queue_ID, Due)
                 /= Path
               then
                  Due := 0;
                  Readable := Queue_Path (Partition, Stage, Queue_ID, Due) = Path;
               end if;
               if not Readable then
                  Stop (Queue_ID, Path,
                        Stabbypossum_Spool_Envelope.V2.Envelope_Status'Image
                          (Decoded));
               end if;
            end if;
            if Readable
              and then Stabbypossum_Spool_Helpers.V2_Is_Timed (Stage)
            then
               Note_Due (Due);
            end if;
            if Readable
              and then Stabbypossum_Spool_Helpers.V2_Can_Claim
                (Stage, Stage, Due, Now_Us)
            then
               Job :=
                 (Queue_ID     => To_Unbounded_String (Queue_ID),
                  State_Value  => Stage,
                  Due_Value    => Due,
                  Payload_Data => Read_Value,
                  Valid        => True,
                  others       => <>);
               if Visit = null then
                  Status := Control_Claimed;
                  return;
               end if;
               Visit (Job, Visit_Stop);
               Job := Empty_Job;
               exit when Visit_Stop;
            end if;
         end;
      end loop;
      Status := No_Eligible_Control;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.io", Event => "claim-failed",
            Reason => Ada.Exceptions.Exception_Name (Error),
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-0b4e7c92-d15a-4f36-8e2b-a9c7f5d03e18",
            Extra => Stabbypossum_Log.Field ("partition", Scheduler_Key (Partition))
              & Stabbypossum_Log.Field ("stage", V2_Stage'Image (Stage))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "partition,stage,retry");
         Job := Empty_Job;
         Status := Claim_IO_Failure;
   end Claim_Or_Walk;

   procedure Claim
     (Partition   : in out Partition_Handle;
      Stage       : V2_Stage;
      Now_Us      : V2_Timestamp;
      Status      : out Claim_Status;
      Job         : out Physical_Job;
      Next_Due_Us : out V2_Timestamp)
   is
      Listed : Boolean;
   begin
      Claim_Or_Walk
        (Partition, Stage, Now_Us, null, Status, Job, Next_Due_Us, Listed);
   end Claim;

   procedure Walk_Due
     (Partition   : in out Partition_Handle;
      Stage       : V2_Stage;
      Now_Us      : V2_Timestamp;
      Visit       : not null access procedure
        (Job : in out Physical_Job; Stop : out Boolean);
      Next_Due_Us : out V2_Timestamp;
      Listed      : out Boolean)
   is
      Status : Claim_Status;
      Job : Physical_Job;
   begin
      Claim_Or_Walk
        (Partition, Stage, Now_Us, Visit, Status, Job,
         Next_Due_Us, Listed);
      Listed := Listed and then Status /= Claim_IO_Failure;
   end Walk_Due;

   procedure Note_Lane_Turn
     (Lane     : Stabbypossum_Spool_Helpers.V2_Lane;
      Was_Full : in out Boolean)
   is
      Door : constant Memory_Queues.Memory_State :=
        Memory_Of (Stabbypossum_Spool_Helpers.V2_Egress_Of (Lane));
      Places : constant Natural := Memory_Queues.Places (Door);
      Limit : constant Positive := Memory_Queues.Limit (Door);
   begin
      if Places + 1 >= Limit then
         Was_Full := True;
      elsif Was_Full and then Places <= Limit / 2 then
         Was_Full := False;
         Stabbypossum_Spool_Wakeup.Signal
           (Stabbypossum_Spool_Helpers.V2_Deferred_Of (Lane));
      end if;
   end Note_Lane_Turn;

   procedure Claim
     (Partition : in out Partition_Handle;
      Stage     : V2_Stage;
      Now_Us    : V2_Timestamp;
      Status    : out Claim_Status;
      Job       : out Physical_Job)
   is
      Next_Due_Us : V2_Timestamp;
   begin
      Claim (Partition, Stage, Now_Us, Status, Job, Next_Due_Us);
   end Claim;

   function Map_Transition
     (Status : Stabbypossum_FS.Mutation_Status) return Transition_Status
   is
   begin
      case Status is
         when Stabbypossum_FS.Mutation_Succeeded =>
            return Transition_Succeeded;
         when Stabbypossum_FS.Source_Missing =>
            return Transition_Source_Missing;
         when Stabbypossum_FS.Target_Exists =>
            return Transition_Target_Exists;
         when Stabbypossum_FS.Invalid_Path =>
            return Transition_Invalid;
         when Stabbypossum_FS.Ambiguous_Result =>
            return Transition_Ambiguous;
         when others =>
            return Transition_IO_Failure;
      end case;
   end Map_Transition;

   procedure Replace_Claimed
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Payload   : String;
      Status    : out Transition_Status)
   is
      Mutation : Stabbypossum_FS.Mutation_Status;
      Path : constant String :=
        Queue_Path
          (Partition, Job.State_Value, To_String (Job.Queue_ID),
           Job.Due_Value);
   begin
      if not Partition.Valid
        or else not Job.Valid
        --  A payload may be rewritten wherever a control can be
        --  claimed and worked, which is every state the scheduler
        --  holds.  The list this replaces named four of them.
        or else Job.State_Value not in V2_Worker_Folder
        or else not Stabbypossum_Spool_Helpers.V2_Is_Schedulable
          (Job.State_Value)
      then
         Status := Transition_Invalid;
         return;
      end if;
      if Job.In_Memory then
         --  In memory the content is in the journal: a rewrite line with
         --  the new content, in the same state, waited for.  Whoever
         --  replaces a payload before going on -- the sanitizer counts its
         --  attempt before it parses -- relies on it being on the disk.
         declare
            Ticket : Long_Long_Integer;
            Accepted : Boolean;
         begin
            Journal.Submit
              (Line ("rewrite", To_String (Job.Queue_ID),
                     To_String (Partition.Name), Job.State_Value,
                     Job.State_Value, "REWRITE", Job.Due_Value, Payload),
               Job.Record_Seq, True, Hand_Off_Wait, Ticket, Accepted);
            if not Accepted then
               Log_Memory (True, "journal-full", "hand-off-timeout", Job);
               Status := Transition_IO_Failure;
               return;
            end if;
            if not Await_Durable (Ticket, Job) then
               Status := Transition_IO_Failure;
               return;
            end if;
            Job.Payload_Data := To_Unbounded_String (Payload);
            Job.Record_Seq := Ticket;
            Status := Transition_Succeeded;
            return;
         end;
      end if;
      Stabbypossum_FS.Durable_Replace_Exact_Spool_File_Under
        (To_String (Partition.Base), Path,
         To_String (Partition.Generation), Payload, Mutation);
      Status := Map_Transition (Mutation);
      if Status = Transition_Succeeded then
         Job.Payload_Data := To_Unbounded_String (Payload);
      elsif Status = Transition_Ambiguous then
         Invalidate_Runtime (Partition, GNAT.Source_Info.Source_Location);
         Drop_Claim (Partition, Job);
      end if;
   exception
      when others =>
         Status := Transition_IO_Failure;
   end Replace_Claimed;

   --  How many controls went to each lane's room because the lane was
   --  full, and when that was last said: producers of several states
   --  count here, the one that finds a minute gone by says it.  No I/O
   --  inside; the line is written after.
   type Lane_Counts is array (Stabbypossum_Spool_Helpers.V2_Lane) of Natural;
   type Lane_Times is
     array (Stabbypossum_Spool_Helpers.V2_Lane) of Ada.Calendar.Time;

   protected Lane_Full_Book is
      procedure Count
        (Lane  : Stabbypossum_Spool_Helpers.V2_Lane;
         Now   : Ada.Calendar.Time;
         Say   : out Boolean;
         Since : out Natural);
   private
      Counts : Lane_Counts := [others => 0];
      Said   : Lane_Times := [others => Ada.Calendar.Time_Of (1970, 1, 1)];
   end Lane_Full_Book;

   protected body Lane_Full_Book is
      procedure Count
        (Lane  : Stabbypossum_Spool_Helpers.V2_Lane;
         Now   : Ada.Calendar.Time;
         Say   : out Boolean;
         Since : out Natural)
      is
         use type Ada.Calendar.Time;
      begin
         Counts (Lane) := Counts (Lane) + 1;
         Say := Now - Said (Lane) >= 60.0;
         Since := Counts (Lane);
         if Say then
            Said (Lane) := Now;
            Counts (Lane) := 0;
         end if;
      end Count;
   end Lane_Full_Book;

   --  A lane refused the place: the control goes to that lane's room, due
   --  when it was, by V2_Lane_Full, and its producer goes on.  From a
   --  memory state, the memory -> folder crossing; from scheduling, one
   --  rename.  Neither wakes the room: the lane does, when it has room.
   procedure Overflow
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Door      : V2_State;
      Payload   : String;
      Status    : out Transition_Status)
   is
      Lane : constant Stabbypossum_Spool_Helpers.V2_Lane :=
        Stabbypossum_Spool_Helpers.V2_Lane_Of (Door);
      Room : constant V2_State := Stabbypossum_Spool_Helpers.V2_Deferred_Of (Lane);
      Due : constant V2_Timestamp := Job.Due_Value;
      Queue_ID : constant String := To_String (Job.Queue_ID);
      Say : Boolean;
      Since : Natural;
   begin
      if not Stabbypossum_Spool_Helpers.V2_Transition_Allowed
        (Job.State_Value, Room, Stabbypossum_Spool_Helpers.V2_Lane_Full)
      then
         Status := Transition_Target_Full;
         return;
      end if;
      if Uses_Memory (Job.State_Value) then
         Memory_Move
           (Partition, Job, Room, Stabbypossum_Spool_Helpers.V2_Lane_Full,
            Due, Payload, Status);
      elsif Move (Partition, Job, Room,
                  Stabbypossum_Spool_Helpers.V2_Lane_Full, Due)
      then
         Status := Transition_Succeeded;
      elsif not Job.Valid then
         Status := Transition_Ambiguous;
      else
         Status := Transition_IO_Failure;
      end if;
      if Status = Transition_Succeeded then
         Lane_Full_Book.Count (Lane, Ada.Calendar.Clock, Say, Since);
         if Say then
            Stabbypossum_Log.Info_XULF
              (Context => "spool.memory", Event => "lane-full",
               Reason => "sent-to-room",
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 20,
               Site => "xulf-8a1c4e27-5b93-4f60-9d2e-1c7b3a5f0e84",
               Extra => Stabbypossum_Log.Field ("lane", State_Name (Door))
                 & Stabbypossum_Log.Field ("room", State_Name (Room))
                 & Stabbypossum_Log.Field ("since-last-line", Since)
                 & Stabbypossum_Log.Field ("queue-id", Queue_ID)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "lane,room,since-last-line,queue-id,retry");
         end if;
      end if;
   end Overflow;

   procedure Move_Claimed
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Target    : V2_State;
      Reason    : V2_Reason;
      Due_Us    : V2_Timestamp;
      Status    : out Transition_Status)
   is
      Source : constant V2_State := Job.State_Value;
   begin
      if not Partition.Valid
        or else not Job.Valid
        or else not Stabbypossum_Spool_Helpers.V2_Transition_Allowed
          (Job.State_Value, Target, Reason)
      then
         Status := Transition_Invalid;
      elsif Uses_Memory (Source) or else Uses_Memory (Target) then
         Memory_Move
           (Partition, Job, Target, Reason, Due_Us,
            To_String (Job.Payload_Data), Status);
         if Status = Transition_Target_Full
           and then Reason = Stabbypossum_Spool_Helpers.V2_Dispatch_Remote
         then
            Overflow
              (Partition, Job, Target, To_String (Job.Payload_Data), Status);
         end if;
      elsif Move (Partition, Job, Target, Reason, Due_Us) then
         Status := Transition_Succeeded;
      elsif not Job.Valid then
         Status := Transition_Ambiguous;
      else
         Status := Transition_IO_Failure;
      end if;
   exception
      when others =>
         Status := Transition_IO_Failure;
   end Move_Claimed;

   procedure Move_Claimed_With_Payload
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Payload   : String;
      Target    : V2_State;
      Reason    : V2_Reason;
      Due_Us    : V2_Timestamp;
      Status    : out Transition_Status)
   is
      Base : constant String := To_String (Partition.Base);
      Source : constant V2_State := Job.State_Value;
      Source_Path : constant String := Queue_Path
        (Partition, Job.State_Value, To_String (Job.Queue_ID), Job.Due_Value);
      Target_Path : constant String := Queue_Path
        (Partition, Target, To_String (Job.Queue_ID), Due_Us);
      Mutation : Stabbypossum_FS.Mutation_Status;

      procedure Fail is
      begin
         Status := Map_Transition (Mutation);
         if Status = Transition_Ambiguous then
            Invalidate_Runtime (Partition, GNAT.Source_Info.Source_Location);
            Drop_Claim (Partition, Job);
         end if;
      end Fail;
   begin
      if not Partition.Valid
        or else not Job.Valid
        or else not Stabbypossum_Spool_Helpers.V2_Transition_Allowed
          (Job.State_Value, Target, Reason)
      then
         Status := Transition_Invalid;
         return;
      end if;
      if Uses_Memory (Source) or else Uses_Memory (Target) then
         Memory_Move (Partition, Job, Target, Reason, Due_Us, Payload, Status);
         if Status = Transition_Target_Full
           and then Reason = Stabbypossum_Spool_Helpers.V2_Dispatch_Remote
         then
            Overflow (Partition, Job, Target, Payload, Status);
         end if;
         return;
      end if;
      --  The control is in one folder at every instant: its new content
      --  replaces the old in place, then one rename moves it.  It used to
      --  be written into the target first and removed from the source
      --  after, so for a while it was in two states at once.
      Move_File
        (Partition, Source_Path, Target, Target_Path, Due_Us, Payload,
         Mutation);
      if Mutation /= Stabbypossum_FS.Mutation_Succeeded then
         Fail;
         return;
      end if;
      Job.State_Value := Target;
      Job.Due_Value := Due_Us;
      Job.Payload_Data := To_Unbounded_String (Payload);
      Status := Transition_Succeeded;
      Announce (Partition, Target);
      Stabbypossum_Delivery_Receipts.Follow
        (Base, Target, To_String (Job.Queue_ID), Payload);
   exception
      when others =>
         Invalidate_Runtime (Partition, GNAT.Source_Info.Source_Location);
         Drop_Claim (Partition, Job);
         Status := Transition_IO_Failure;
   end Move_Claimed_With_Payload;

   procedure Acknowledge
     (Partition : in out Partition_Handle;
      Job       : in out Physical_Job;
      Status    : out Transition_Status)
   is
   begin
      if not Partition.Valid
        or else not Job.Valid
      then
         Status := Transition_Invalid;
      elsif Acknowledge (Partition, Job) then
         Status := Transition_Succeeded;
      elsif not Job.Valid then
         Status := Transition_Ambiguous;
      else
         Status := Transition_IO_Failure;
      end if;
   exception
      when others =>
         Status := Transition_IO_Failure;
   end Acknowledge;

   --  Layouts before the transactional stages parked claimed controls
   --  under sanitizing/<generation>/<shard>/ and active/<generation>/
   --  <shard>/.  Anything still there after an upgrade goes back where it
   --  belongs (acquired: ingress; a sanitized input: validation; anything
   --  else: ready or waiting by its due date) and the emptied tree is
   --  removed.  A control a worker held is canonical and already
   --  validated, so it goes straight back to the dispatcher.
   --  A state directory that was renamed (sanitization -> ingress,
   --  validation/pre -> validation) keeps its controls under the old path
   --  after an upgrade.  Both old and new hold <shard>/<control>, so the
   --  controls move shard by shard and the emptied old tree is removed.
   --  This must run before the layout is scanned: "pre" is not a shard
   --  name and would make the partition look invalid.
   procedure Sweep_Renamed_State
     (Partition : in out Partition_Handle;
      Old_Path  : String;
      Target    : V2_State)
   is
      Base : constant String := To_String (Partition.Base);
      Root : constant String := Join (To_String (Partition.Root), Old_Path);
      Target_Root : constant String := State_Root (Partition, Target);
      Shard : Unbounded_String;

      procedure Log (Failed : Boolean; Reason, Path, Target_Name : String) is
         Extra : constant String :=
           Stabbypossum_Log.Field ("path", Path)
           & Stabbypossum_Log.Field ("target", Target_Name)
           & Stabbypossum_Log.Field
             ("retry", (if Failed then "true" else "false"));
      begin
         if Failed then
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.recovery", Event => "renamed-state",
               Reason => Reason,
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-3f7c9e12-84ab-4d50-9c6e-1b0d7a4f2e88",
               Extra => Extra, Required_Fields => "path,target,retry");
         else
            Stabbypossum_Log.Info_XULF
              (Context => "spool-v2.recovery", Event => "renamed-state",
               Reason => Reason,
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-6d2b8a41-0f35-4e97-b8c3-5a9e17d40c62",
               Extra => Extra, Required_Fields => "path,target,retry");
         end if;
      end Log;

      procedure Sweep_File
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Target_Dir : constant String :=
           Join (Target_Root, To_String (Shard));
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Ordinary_File
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name
             (Name)
         then
            return;
         end if;
         if not Create_Directory (Base, Target_Dir) then
            Log (True, "target-unavailable", Path, Target_Dir);
            return;
         end if;
         Stabbypossum_FS.Durable_Rename_No_Replace_Under
           (Base, Path, Join (Target_Dir, Name), Mutation);
         Log (Mutation /= Stabbypossum_FS.Mutation_Succeeded,
              (if Mutation = Stabbypossum_FS.Mutation_Succeeded
               then "recovered"
               else Stabbypossum_FS.Mutation_Status'Image (Mutation)),
              Path, Join (Target_Dir, Name));
      end Sweep_File;

      procedure Sweep_Shard
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Shard_Name (Name)
         then
            return;
         end if;
         Shard := To_Unbounded_String (Name);
         if Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Path, Sweep_File'Access)
         then
            Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
              (Base, Path, Mutation);
         end if;
      end Sweep_Shard;

      Mutation : Stabbypossum_FS.Mutation_Status;
   begin
      if not Ada.Directories.Exists (Root) then
         return;
      end if;
      if Stabbypossum_FS.Scan_Immediate_Entries_Under
        (Root, Sweep_Shard'Access)
      then
         Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
           (Base, Root, Mutation);
      end if;
   exception
      when Failure : others =>
         Log (True, Ada.Exceptions.Exception_Name (Failure), Root, Target_Root);
   end Sweep_Renamed_State;

   --  Directories that were merged keep their controls under the old
   --  names after an upgrade: quarantine/failed/exhausted became
   --  terminal/, scheduled/deferred became waiting/.  All of them hold
   --  <bucket>/<shard>/<control>, so the controls move keeping bucket and
   --  shard; which of the merged states a control came from is already in
   --  its envelope.
   procedure Sweep_Merged_State
     (Partition : in out Partition_Handle;
      Old_Names : String;
      Target    : V2_State)
   is
      Base : constant String := To_String (Partition.Base);
      Terminal_Root : constant String := State_Root (Partition, Target);

      procedure Log (Failed : Boolean; Reason, Path, Target : String) is
         Extra : constant String :=
           Stabbypossum_Log.Field ("path", Path)
           & Stabbypossum_Log.Field ("target", Target)
           & Stabbypossum_Log.Field
             ("retry", (if Failed then "true" else "false"));
      begin
         if Failed then
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.recovery", Event => "merged-state",
               Reason => Reason,
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-99a37b5f-f9e1-4a7d-8040-db2af70455df",
               Extra => Extra, Required_Fields => "path,target,retry");
         else
            Stabbypossum_Log.Info_XULF
              (Context => "spool-v2.recovery", Event => "merged-state",
               Reason => Reason,
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-8691d580-c071-4e7f-9a6c-49bb34fe4ba9",
               Extra => Extra, Required_Fields => "path,target,retry");
         end if;
      end Log;

      procedure Sweep_Tree (Old_Name : String) is
         Root : constant String :=
           Join (To_String (Partition.Root), Old_Name);
         Bucket : Unbounded_String;
         Shard  : Unbounded_String;

         procedure Sweep_File
           (Path : String;
            Name : String;
            Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
         is
            Target_Dir : constant String :=
              Join (Join (Terminal_Root, To_String (Bucket)),
                    To_String (Shard));
            Mutation : Stabbypossum_FS.Mutation_Status;
         begin
            if Kind /= Stabbypossum_FS_Helpers.Entry_Ordinary_File
              or else not Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name
                (Name)
            then
               return;
            end if;
            if not Create_Directory
              (Base, Join (Terminal_Root, To_String (Bucket)))
              or else not Create_Directory (Base, Target_Dir)
            then
               Log (True, "target-unavailable", Path, Target_Dir);
               return;
            end if;
            Stabbypossum_FS.Durable_Rename_No_Replace_Under
              (Base, Path, Join (Target_Dir, Name), Mutation);
            Log (Mutation /= Stabbypossum_FS.Mutation_Succeeded,
                 (if Mutation = Stabbypossum_FS.Mutation_Succeeded
                  then "recovered"
                  else Stabbypossum_FS.Mutation_Status'Image (Mutation)),
                 Path, Join (Target_Dir, Name));
         end Sweep_File;

         procedure Sweep_Shard
           (Path : String;
            Name : String;
            Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
         is
            Mutation : Stabbypossum_FS.Mutation_Status;
         begin
            if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
              or else not Stabbypossum_Spool_Helpers.Valid_V2_Shard_Name (Name)
            then
               return;
            end if;
            Shard := To_Unbounded_String (Name);
            if Stabbypossum_FS.Scan_Immediate_Entries_Under
              (Path, Sweep_File'Access)
            then
               Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
                 (Base, Path, Mutation);
            end if;
         end Sweep_Shard;

         procedure Sweep_Bucket
           (Path : String;
            Name : String;
            Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
         is
            Mutation : Stabbypossum_FS.Mutation_Status;
         begin
            if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
              or else not
                (if Stabbypossum_Spool_Helpers.V2_State_Shape_Of (Target) =
                   Stabbypossum_Spool_Helpers.V2_Month_Bucketed
                 then Stabbypossum_Spool_Helpers.Valid_V2_Month_Bucket (Name)
                 else Stabbypossum_Spool_Helpers.Valid_V2_Minute_Bucket (Name))
            then
               return;
            end if;
            Bucket := To_Unbounded_String (Name);
            if Stabbypossum_FS.Scan_Immediate_Entries_Under
              (Path, Sweep_Shard'Access)
            then
               Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
                 (Base, Path, Mutation);
            end if;
         end Sweep_Bucket;

         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if not Ada.Directories.Exists (Root) then
            return;
         end if;
         if Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Root, Sweep_Bucket'Access)
         then
            Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
              (Base, Root, Mutation);
         end if;
      end Sweep_Tree;
      First : Positive := Old_Names'First;
   begin
      --  Old_Names is a comma-separated list of the directories to drain.
      for Index in Old_Names'Range loop
         if Old_Names (Index) = ',' then
            Sweep_Tree (Old_Names (First .. Index - 1));
            First := Index + 1;
         end if;
      end loop;
      if First <= Old_Names'Last then
         Sweep_Tree (Old_Names (First .. Old_Names'Last));
      end if;
   exception
      when Failure : others =>
         Log (True, Ada.Exceptions.Exception_Name (Failure), Terminal_Root, "");
   end Sweep_Merged_State;

   procedure Sweep_Owner_Tree
     (Partition : in out Partition_Handle;
      Old_Name  : String;
      Now_Us    : V2_Timestamp)
   is
      Base : constant String := To_String (Partition.Base);
      Root : constant String := Join (To_String (Partition.Root), Old_Name);

      procedure Log (Failed : Boolean; Reason, Path, Target : String) is
         Extra : constant String :=
           Stabbypossum_Log.Field ("path", Path)
           & Stabbypossum_Log.Field ("target", Target)
           & Stabbypossum_Log.Field ("retry", (if Failed then "true" else "false"));
      begin
         if Failed then
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.recovery", Event => "owner-tree",
               Reason => Reason,
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-9c593d18-b1fc-45eb-8fc6-76d044d18cbe",
               Extra => Extra, Required_Fields => "path,target,retry");
         else
            Stabbypossum_Log.Info_XULF
              (Context => "spool-v2.recovery", Event => "owner-tree",
               Reason => Reason,
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-52cb5236-ea2a-452d-baaf-2ac42cbe9ff6",
               Extra => Extra, Required_Fields => "path,target,retry");
         end if;
      end Log;

      procedure Sweep_File (Path : String; Name : String) is
         Value : Unbounded_String;
         Read_Status : Stabbypossum_FS.Bounded_Read_Status;
         Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
         Envelope_Status : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if not Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name (Name) then
            return;
         end if;
         Stabbypossum_FS.Read_Exact_File_Under
           (Base, Path,
            Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes,
            Value, Read_Status);
         if Read_Status /= Stabbypossum_FS.Read_Succeeded then
            Log (True, "read-failed", Path, "");
            return;
         end if;
         Stabbypossum_Spool_Envelope.V2.Decode
           (To_String (Value), Stabbypossum_Spool_Helpers.V2_Tmp,
            Stabbypossum_Spool_Helpers.V2_Queue_ID_From_File_Name (Name),
            Envelope, Envelope_Status);
         if Envelope_Status /= Stabbypossum_Spool_Envelope.V2.Envelope_OK
           or else not Stabbypossum_Spool_Envelope.V2.Is_Valid (Envelope)
         then
            Log (True, "undecodable-control", Path, "");
            return;
         end if;
         declare
            Due : constant V2_Timestamp :=
              Stabbypossum_Spool_Envelope.V2.Due_Us (Envelope);
            --  What this control was doing decides why it is being
            --  taken back in; where that leads is the table's to say.
            --  It used to name the four destinations here, which made
            --  this the only place in the spool that moved a control
            --  into a state without asking -- and one of the four,
            --  straight into validation, is a placement no reason in
            --  the table allows.
            Reason : constant V2_Reason :=
              (if Stabbypossum_Spool_Envelope.V2.Form (Envelope) =
                 Stabbypossum_Spool_Envelope_Helpers.Acquired_Form
               then Stabbypossum_Spool_Helpers.V2_Recover_To_Ingress
               elsif Old_Name = "sanitizing"
                 and then Stabbypossum_Spool_Envelope.V2.Kind (Envelope) =
                   Stabbypossum_Spool_Envelope_Helpers.Input_Job
               then Stabbypossum_Spool_Helpers.V2_Recover_To_Validation
               elsif Due <= Now_Us
               then Stabbypossum_Spool_Helpers.V2_Recover_To_Ready
               else Stabbypossum_Spool_Helpers.V2_Recover_To_Scheduling);
            Target : constant V2_State :=
              Stabbypossum_Spool_Helpers.V2_Next_State (Reason);
            Target_Path : constant String := Queue_Path
              (Partition, Target,
               Stabbypossum_Spool_Helpers.V2_Queue_ID_From_File_Name (Name),
               Due);
         begin
            --  Asked, not assumed: a recovery that would put a control
            --  somewhere the machine does not allow stops here rather
            --  than leaving it in a directory nothing will look at.
            if not Stabbypossum_Spool_Helpers.V2_Transition_Allowed
              (Stabbypossum_Spool_Helpers.V2_Tmp, Target, Reason)
            then
               Log (True, "recovery-not-permitted", Path, Target_Path);
               return;
            end if;
            if not Ensure_State_Leaf (Partition, Target, Due) then
               Log (True, "target-unavailable", Path, Target_Path);
               return;
            end if;
            Stabbypossum_FS.Durable_Rename_No_Replace_Under
              (Base, Path, Target_Path, Mutation);
            Log (Mutation /= Stabbypossum_FS.Mutation_Succeeded,
                 (if Mutation = Stabbypossum_FS.Mutation_Succeeded
                  then "recovered"
                  else Stabbypossum_FS.Mutation_Status'Image (Mutation)),
                 Path, Target_Path);
         end;
      end Sweep_File;

      procedure Sweep_Entry
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind);

      procedure Sweep_Entry
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Scanned : Boolean;
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind = Stabbypossum_FS_Helpers.Entry_Directory then
            Scanned := Stabbypossum_FS.Scan_Immediate_Entries_Under
              (Path, Sweep_Entry'Access);
            if Scanned then
               Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
                 (Base, Path, Mutation);
            end if;
         elsif Kind = Stabbypossum_FS_Helpers.Entry_Ordinary_File then
            Sweep_File (Path, Name);
         end if;
      end Sweep_Entry;
   begin
      if not Ada.Directories.Exists (Root) then
         return;
      end if;
      Sweep_Entry (Root, Old_Name, Stabbypossum_FS_Helpers.Entry_Directory);
   exception
      when Failure : others =>
         Log (True, Ada.Exceptions.Exception_Name (Failure), Root, "");
   end Sweep_Owner_Tree;

   --  Before the door had lanes, deliveries went out of one egress
   --  folder and waited in one deferred folder.  Each control left in
   --  them moves, by one rename, into the lane of its destination --
   --  egress to egress-k, deferred to deferred-k -- keeping its shard
   --  and, from deferred, its minute; the emptied old tree goes.  Like
   --  the other old layouts swept here, the two old folders are not in
   --  the machine: this is their only reader.  A control whose move
   --  fails stays where it is, said at ERROR, and the next sweep moves
   --  it: the next start, or the queue loop's hourly one, which runs
   --  while an old folder is still there.
   --
   --  An envelope that does not decode names no destination; it goes to
   --  the lane of none, whose thread stops it in terminal and says why.
   procedure Sweep_Into_Lanes
     (Partition : in out Partition_Handle;
      Old_Name  : String;
      Waiting   : Boolean)
   is
      Base   : constant String := To_String (Partition.Base);
      Root   : constant String := Join (To_String (Partition.Root), Old_Name);
      Bucket : Unbounded_String;
      Shard  : Unbounded_String;
      Moved  : Natural := 0;
      Failed : Natural := 0;

      procedure Fail (Reason, Path, Target : String) is
      begin
         Failed := Failed + 1;
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.recovery", Event => "lane-move-failed",
            Reason => Reason,
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-4b1e8c37-92d5-4f6a-b0c3-7e5d1a9f2c48",
            Extra => Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("target", Target)
              & Stabbypossum_Log.Field ("retry", "next-sweep"),
            Required_Fields => "path,target,retry");
      end Fail;

      procedure Sweep_File
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Value       : Unbounded_String;
         Read_Status : Stabbypossum_FS.Bounded_Read_Status;
         Envelope    : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
         Decoded     : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
         Mutation    : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Ordinary_File
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name
             (Name)
         then
            return;
         end if;
         Stabbypossum_FS.Read_Exact_File_Under
           (Base, Path,
            Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes,
            Value, Read_Status);
         if Read_Status /= Stabbypossum_FS.Read_Succeeded then
            Fail (Stabbypossum_FS.Bounded_Read_Status'Image (Read_Status),
                  Path, "");
            return;
         end if;
         Stabbypossum_Spool_Envelope.V2.Decode
           (To_String (Value),
            (if Waiting then Stabbypossum_Spool_Helpers.V2_Deferred_0
             else Stabbypossum_Spool_Helpers.V2_Egress_0),
            Stabbypossum_Spool_Helpers.V2_Queue_ID_From_File_Name (Name),
            Envelope, Decoded);
         declare
            Lane : constant Stabbypossum_Spool_Helpers.V2_Lane :=
              Stabbypossum_Spool_Envelope.V2.Destination_Lane (Envelope);
            Target_Root : constant String :=
              State_Root
                (Partition,
                 (if Waiting
                  then Stabbypossum_Spool_Helpers.V2_Deferred_Of (Lane)
                  else Stabbypossum_Spool_Helpers.V2_Egress_Of (Lane)));
            Container : constant String :=
              (if Waiting then Join (Target_Root, To_String (Bucket))
               else Target_Root);
            Target_Dir : constant String :=
              Join (Container, To_String (Shard));
         begin
            if not Create_Directory (Base, Container)
              or else not Create_Directory (Base, Target_Dir)
            then
               Fail ("target-unavailable", Path, Target_Dir);
               return;
            end if;
            Stabbypossum_FS.Durable_Rename_No_Replace_Under
              (Base, Path, Join (Target_Dir, Name), Mutation);
            if Mutation = Stabbypossum_FS.Mutation_Succeeded then
               Moved := Moved + 1;
            else
               Fail (Stabbypossum_FS.Mutation_Status'Image (Mutation),
                     Path, Join (Target_Dir, Name));
            end if;
         end;
      exception
         when Error : others =>
            Fail (Ada.Exceptions.Exception_Name (Error), Path, "");
      end Sweep_File;

      procedure Sweep_Shard
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Shard_Name (Name)
         then
            return;
         end if;
         Shard := To_Unbounded_String (Name);
         if Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Path, Sweep_File'Access)
         then
            Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
              (Base, Path, Mutation);
         end if;
      end Sweep_Shard;

      procedure Sweep_Bucket
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Minute_Bucket (Name)
         then
            return;
         end if;
         Bucket := To_Unbounded_String (Name);
         if Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Path, Sweep_Shard'Access)
         then
            Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
              (Base, Path, Mutation);
         end if;
      end Sweep_Bucket;

      Mutation : Stabbypossum_FS.Mutation_Status;
   begin
      if not Ada.Directories.Exists (Root) then
         return;
      end if;
      if not Stabbypossum_FS.Scan_Immediate_Entries_Under
        (Root, (if Waiting then Sweep_Bucket'Access else Sweep_Shard'Access))
      then
         Fail ("old-folder-not-fully-listed", Root, "");
      else
         Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
           (Base, Root, Mutation);
      end if;
      Stabbypossum_Log.Info_XULF
        (Context => "spool-v2.recovery", Event => "lanes-upgrade",
         Reason => (if Failed = 0 then "moved" else "moved-with-failures"),
         File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
         Site => "xulf-9e3a6d14-5c27-4b80-a1f9-2d6c8e0b7a53",
         Extra => Stabbypossum_Log.Field ("partition", To_String (Partition.Name))
           & Stabbypossum_Log.Field ("folder", Old_Name)
           & Stabbypossum_Log.Field ("moved", Moved)
           & Stabbypossum_Log.Field ("failed", Failed)
           & Stabbypossum_Log.Field
             ("retry", (if Failed = 0 then "false" else "next-sweep")),
         Required_Fields => "partition,folder,moved,failed,retry");
   exception
      when Error : others =>
         Fail (Ada.Exceptions.Exception_Name (Error), Root, "");
   end Sweep_Into_Lanes;

   --  The flags hold only what comes in (doc/remote-policy.md): a message
   --  of ours that an older release filed in tarpit or rate for a later
   --  minute is filed in the running one, and its worker asks again at
   --  once, by the rule of now.  One move inside its state, as rate
   --  makes when it sets a new hour; the envelope is left as it is.
   procedure Bring_Outbound_Due
     (Partition : in out Partition_Handle;
      Now_Us    : V2_Timestamp)
   is
      Base   : constant String := To_String (Partition.Base);
      Now    : constant String := Minute_Bucket (Now_Us);
      Root   : Unbounded_String;
      State  : V2_State := Stabbypossum_Spool_Helpers.V2_Tarpit;
      Shard  : Unbounded_String;
      Moved  : Natural := 0;
      Failed : Natural := 0;

      procedure Fail (Reason, Path : String) is
      begin
         Failed := Failed + 1;
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.recovery", Event => "outbound-due-failed",
            Reason => Reason,
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-2cdbded3-7a45-44c4-8de0-cca1ee669c97",
            Extra => Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("retry", "next-startup"),
            Required_Fields => "path,retry");
      end Fail;

      procedure Bring_File
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Value       : Unbounded_String;
         Read_Status : Stabbypossum_FS.Bounded_Read_Status;
         Envelope    : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
         Decoded     : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
         Mutation    : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Ordinary_File
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name
             (Name)
         then
            return;
         end if;
         Stabbypossum_FS.Read_Exact_File_Under
           (Base, Path,
            Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes,
            Value, Read_Status);
         if Read_Status /= Stabbypossum_FS.Read_Succeeded then
            Fail (Stabbypossum_FS.Bounded_Read_Status'Image (Read_Status), Path);
            return;
         end if;
         Stabbypossum_Spool_Envelope.V2.Decode
           (To_String (Value), State,
            Stabbypossum_Spool_Helpers.V2_Queue_ID_From_File_Name (Name),
            Envelope, Decoded);
         --  What cannot be read is left where it is, for the worker and
         --  the repair to judge as always.
         if Decoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK
           or else Stabbypossum_Spool_Envelope.V2.Kind (Envelope)
             /= Stabbypossum_Spool_Envelope_Helpers.Output_Job
         then
            return;
         end if;
         declare
            Container  : constant String := Join (To_String (Root), Now);
            Target_Dir : constant String := Join (Container, To_String (Shard));
         begin
            if not Create_Directory (Base, Container)
              or else not Create_Directory (Base, Target_Dir)
            then
               Fail ("target-unavailable", Target_Dir);
               return;
            end if;
            Stabbypossum_FS.Durable_Rename_No_Replace_Under
              (Base, Path, Join (Target_Dir, Name), Mutation);
            if Mutation = Stabbypossum_FS.Mutation_Succeeded then
               Moved := Moved + 1;
            else
               Fail (Stabbypossum_FS.Mutation_Status'Image (Mutation), Path);
            end if;
         end;
      exception
         when Error : others =>
            Fail (Ada.Exceptions.Exception_Name (Error), Path);
      end Bring_File;

      procedure Bring_Shard
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Shard_Name (Name)
         then
            return;
         end if;
         Shard := To_Unbounded_String (Name);
         if Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Path, Bring_File'Access)
         then
            Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
              (Base, Path, Mutation);
         else
            Fail ("shard-not-fully-listed", Path);
         end if;
      end Bring_Shard;

      --  Only a minute still to come: one already begun is due anyway.
      procedure Bring_Bucket
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Minute_Bucket (Name)
           or else Minute_Bucket_Start (Name) <= Minute_Bucket_Start (Now)
         then
            return;
         end if;
         if Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Path, Bring_Shard'Access)
         then
            Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
              (Base, Path, Mutation);
         else
            Fail ("bucket-not-fully-listed", Path);
         end if;
      end Bring_Bucket;
      procedure Bring_State (Held : V2_State) is
      begin
         State := Held;
         Root := To_Unbounded_String (State_Root (Partition, Held));
         if Ada.Directories.Exists (To_String (Root))
           and then not Stabbypossum_FS.Scan_Immediate_Entries_Under
             (To_String (Root), Bring_Bucket'Access)
         then
            Fail ("state-not-fully-listed", To_String (Root));
         end if;
      end Bring_State;
   begin
      Bring_State (Stabbypossum_Spool_Helpers.V2_Tarpit);
      Bring_State (Stabbypossum_Spool_Helpers.V2_Rate);
      if Moved > 0 or else Failed > 0 then
         Stabbypossum_Log.Info_XULF
           (Context => "spool-v2.recovery", Event => "outbound-due",
            Reason => (if Failed = 0 then "moved" else "moved-with-failures"),
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-ec10f71a-2a3d-4712-ac9c-a2360ade0075",
            Extra => Stabbypossum_Log.Field ("partition", To_String (Partition.Name))
              & Stabbypossum_Log.Field ("moved", Moved)
              & Stabbypossum_Log.Field ("failed", Failed)
              & Stabbypossum_Log.Field
                ("retry", (if Failed = 0 then "false" else "next-startup")),
            Required_Fields => "partition,moved,failed,retry");
      end if;
   exception
      when Error : others =>
         Fail (Ada.Exceptions.Exception_Name (Error), To_String (Partition.Root));
   end Bring_Outbound_Due;

   --  At startup, before any folder has a thread, put back what a process
   --  that stopped half way through a write left behind.  While threads
   --  run a staging file is a write in progress; before they start it can
   --  only be a dead one, so this is the one moment the two are told apart.
   --
   --    <id>.json.new.tmp       a write that never finished.  It never
   --                            had a payload's name, so it is no payload:
   --                            deleted.
   --    <id>.json.<g>.replace.tmp
   --                            the new content of a rewrite.  With the
   --                            payload still there the rewrite did not
   --                            happen: deleted.  Without it, kept and
   --                            reported -- it may be the only copy.
   --    a payload that does not decode, or is not where its due date
   --    puts it, goes to terminal -- in terminal it stays, and is reported.
   --    a bucket the last run emptied is removed.
   --
   --  Nothing is remembered: the next start reads the disk again.
   procedure Repair_Partition
     (Partition : Partition_Handle;
      Now_Us    : V2_Timestamp)
   is
      type Repair_Entry is record
         Path        : Unbounded_String;
         Queue_ID    : Unbounded_String;
         Container   : Unbounded_String;
         Entry_State : V2_State := Stabbypossum_Spool_Helpers.V2_Tmp;
         Temporary   : Boolean := False;
         Replacement : Boolean := False;
      end record;
      package Entry_Vectors is new Ada.Containers.Vectors
        (Index_Type => Natural, Element_Type => Repair_Entry);
      type Repair_Container is record
         Path : Unbounded_String;
      end record;
      package Container_Vectors is new Ada.Containers.Vectors
        (Index_Type => Natural, Element_Type => Repair_Container);

      Entries : Entry_Vectors.Vector;
      Containers : Container_Vectors.Vector;
      Scan_Valid : Boolean := True;
      Retained_Item : exception;
      Current_Path : Unbounded_String;

      procedure Log_Residual (Path, Operation, Result : String) is
      begin
         Stabbypossum_Log.Warn_XULF
           (Context => "spool-v2.repair", Event => "item-retained",
            Reason => "repair-item-unavailable",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-044b50e7-0a95-4c5a-b612-a2f985aaeb7b",
            Extra => Stabbypossum_Log.Field ("action", "retain-item")
              & Stabbypossum_Log.Field ("source", Path)
              & Stabbypossum_Log.Field ("operation", Operation)
              & Stabbypossum_Log.Field ("status", Result)
              & Stabbypossum_Log.Field ("partition", To_String (Partition.Name))
              & Stabbypossum_Log.Field ("retry", "next-startup"),
            Required_Fields => "action,source,operation,status,partition,retry");
      end Log_Residual;

      procedure Retain (Operation, Result : String) is
      begin
         Log_Residual (To_String (Current_Path), Operation, Result);
         raise Retained_Item;
      end Retain;

      Control_Length : constant Natural :=
        Stabbypossum_Spool_Helpers.V2_Queue_File_Length;

      function Is_New_Temporary (Name : String) return Boolean is
        (Name'Length = Control_Length + 8
         and then Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name
           (Name (Name'First .. Name'First + Control_Length - 1))
         and then Name (Name'Last - 7 .. Name'Last) = ".new.tmp");

      function Is_Replacement_Temporary (Name : String) return Boolean is
        (Name'Length = Control_Length + 1
           + Stabbypossum_Spool_Helpers.V2_Queue_ID_Length + 12
         and then Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name
           (Name (Name'First .. Name'First + Control_Length - 1))
         and then Name (Name'First + Control_Length) = '.'
         and then Name (Name'Last - 11 .. Name'Last) = ".replace.tmp");

      function Scan_Shards
        (Root        : String;
         Entry_State : V2_State;
         Container   : String) return Boolean
      is
         Complete : Boolean := True;

         procedure Scan_Shard (Path, Name : String) is
            Shard : constant Character := Name (Name'First);

            procedure Add_File
              (File_Path : String;
               File_Name : String;
               Kind      : Stabbypossum_FS.Filesystem_Entry_Kind)
            is
               Is_Control : constant Boolean :=
                 Stabbypossum_Spool_Helpers.Valid_V2_Control_File_Name
                   (File_Name);
               Is_Tmp : constant Boolean := Is_New_Temporary (File_Name);
               Is_Replacement : constant Boolean :=
                 Is_Replacement_Temporary (File_Name);
            begin
               if Kind /= Stabbypossum_FS_Helpers.Entry_Ordinary_File
                 or else not (Is_Control or else Is_Tmp or else Is_Replacement)
               then
                  Log_Residual (File_Path, "inspect-control", "invalid-file-kind-or-name");
                  return;
               end if;
               declare
                  ID : constant String :=
                    File_Name (File_Name'First .. File_Name'First + 19);
                  Metadata : constant
                    Stabbypossum_Spool_Helpers.V2_Queue_ID_Metadata :=
                      Stabbypossum_Spool_Helpers.Parse_V2_Queue_ID (ID);
               begin
                  if not Metadata.Valid
                    or else Stabbypossum_Spool_Helpers.V2_Shard
                      (Metadata.Timestamp_Us, Metadata.Sequence) /= Shard
                  then
                     Log_Residual (File_Path, "inspect-control", "invalid-queue-id-or-shard");
                     return;
                  end if;
                  Entries.Append
                    (Repair_Entry'
                       (Path        => To_Unbounded_String (File_Path),
                        Queue_ID    => To_Unbounded_String (ID),
                        Container   => To_Unbounded_String (Container),
                        Entry_State => Entry_State,
                        Temporary   => Is_Tmp,
                        Replacement => Is_Replacement));
               end;
            end Add_File;
         begin
            if not Stabbypossum_FS.Scan_Immediate_Entries_Under
              (Path, Add_File'Access)
            then
               Complete := False;
            end if;
         end Scan_Shard;

         procedure Add_Shard
           (Path : String;
            Name : String;
            Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
         is
         begin
            if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
              or else not Stabbypossum_Spool_Helpers.Valid_V2_Shard_Name (Name)
            then
               Log_Residual (Path, "scan-shards", "unexpected-entry-skipped");
            else
               Scan_Shard (Path, Name);
            end if;
         end Add_Shard;
      begin
         return Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Root, Add_Shard'Access)
           and then Complete;
      end Scan_Shards;

      function Scan_State (Entry_State : V2_State) return Boolean is
         Root : constant String := State_Root (Partition, Entry_State);

         procedure Add_Container
           (Path : String;
            Name : String;
            Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
         is
            Valid_Name : Boolean := False;
         begin
            if Kind /= Stabbypossum_FS_Helpers.Entry_Directory then
               Log_Residual
                 (Path, "scan-state-" & State_Name (Entry_State),
                  "unexpected-file-skipped");
               return;
            end if;
            case Stabbypossum_Spool_Helpers.V2_State_Shape_Of (Entry_State) is
               when Stabbypossum_Spool_Helpers.V2_Flat =>
                  Valid_Name := False;
               when Stabbypossum_Spool_Helpers.V2_Minute_Bucketed =>
                  Valid_Name :=
                    Stabbypossum_Spool_Helpers.Valid_V2_Minute_Bucket (Name);
               when Stabbypossum_Spool_Helpers.V2_Month_Bucketed =>
                  Valid_Name :=
                    Stabbypossum_Spool_Helpers.Valid_V2_Month_Bucket (Name);
            end case;
            if not Valid_Name then
               Log_Residual
                 (Path, "scan-state-" & State_Name (Entry_State),
                  "unexpected-container-skipped");
            elsif not Scan_Shards (Path, Entry_State, Name) then
               Scan_Valid := False;
            else
               Containers.Append
                 (Repair_Container'(Path => To_Unbounded_String (Path)));
            end if;
         end Add_Container;
      begin
         if not Ada.Directories.Exists (Root) then
            return True;
         elsif Stabbypossum_Spool_Helpers.V2_State_Shape_Of (Entry_State) =
           Stabbypossum_Spool_Helpers.V2_Flat
         then
            return Scan_Shards (Root, Entry_State, "");
         end if;
         return Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Root, Add_Container'Access);
      end Scan_State;

      procedure Move_To_Terminal (Item : Repair_Entry) is
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         if not Stabbypossum_Spool_Helpers.V2_Transition_Allowed
           (Item.Entry_State, Stabbypossum_Spool_Helpers.V2_Terminal,
            Stabbypossum_Spool_Helpers.V2_Startup_Invalid)
           or else not Ensure_State_Leaf
             (Partition, Stabbypossum_Spool_Helpers.V2_Terminal, Now_Us)
         then
            Retain ("prepare-terminal", "transition-or-target-unavailable");
         end if;
         Stabbypossum_FS.Durable_Rename_No_Replace_Under
           (To_String (Partition.Base), To_String (Item.Path),
            Queue_Path
              (Partition, Stabbypossum_Spool_Helpers.V2_Terminal,
               To_String (Item.Queue_ID), Now_Us),
            Mutation);
         if Mutation /= Stabbypossum_FS.Mutation_Succeeded then
            Retain ("rename-to-terminal", Mutation'Image);
         end if;
      end Move_To_Terminal;

      procedure Delete_Remnant (Path : String) is
         Mutation : Stabbypossum_FS.Mutation_Status;
      begin
         Stabbypossum_FS.Durable_Unlink_Spool_File_Under
           (To_String (Partition.Base), Path, Mutation);
         if Mutation not in Stabbypossum_FS.Mutation_Succeeded
           | Stabbypossum_FS.Source_Missing
         then
            Retain ("unlink-remnant", Mutation'Image);
         end if;
      end Delete_Remnant;

      --  A bucket is removed only when every one of its shards is empty.
      procedure Remove_Empty_Container (Root : String) is
         Mutation : Stabbypossum_FS.Mutation_Status;

         procedure Remove_Path (Path : String) is
         begin
            Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
              (To_String (Partition.Base), Path, Mutation);
            if Mutation not in Stabbypossum_FS.Mutation_Succeeded
              | Stabbypossum_FS.Source_Missing
              | Stabbypossum_FS.Directory_Not_Empty
            then
               Log_Residual (Path, "remove-empty-container", Mutation'Image);
            end if;
         end Remove_Path;
      begin
         for Shard in Character range '0' .. '9' loop
            Remove_Path (Join (Root, String'(1 => Shard)));
         end loop;
         for Shard in Character range 'A' .. 'F' loop
            Remove_Path (Join (Root, String'(1 => Shard)));
         end loop;
         Remove_Path (Root);
      end Remove_Empty_Container;

      procedure Repair (Item : Repair_Entry) is
      begin
         Current_Path := Item.Path;
         if Item.Temporary then
            Delete_Remnant (To_String (Item.Path));
         elsif Item.Replacement then
            case Stabbypossum_FS.Probe_Path_Under
              (To_String (Partition.Base),
               Ada.Directories.Compose
                 (Ada.Directories.Containing_Directory (To_String (Item.Path)),
                  To_String (Item.Queue_ID) & ".json"))
            is
               when Stabbypossum_FS.Probe_Present =>
                  Delete_Remnant (To_String (Item.Path));
               when Stabbypossum_FS.Probe_Missing =>
                  Retain ("probe-replacement-owner", "source-missing");
               when Stabbypossum_FS.Probe_Indeterminate =>
                  Retain ("probe-replacement-owner", "probe-indeterminate");
            end case;
         else
            declare
               Value : Unbounded_String;
               Read_Status : Stabbypossum_FS.Bounded_Read_Status;
               Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
               Decoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
               In_Place : Boolean;
            begin
               Stabbypossum_FS.Read_Exact_File_Under
                 (To_String (Partition.Base), To_String (Item.Path),
                  Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes,
                  Value, Read_Status);
               if Read_Status /= Stabbypossum_FS.Read_Succeeded then
                  Retain ("read-control", Read_Status'Image);
               end if;
               Stabbypossum_Spool_Envelope.V2.Decode
                 (To_String (Value), Item.Entry_State,
                  To_String (Item.Queue_ID), Envelope, Decoded);
               In_Place :=
                 Decoded = Stabbypossum_Spool_Envelope.V2.Envelope_OK
                 and then Stabbypossum_Spool_Envelope.V2.Is_Valid (Envelope)
                 --  Its minute bucket is not compared with the envelope's
                 --  due: a step that sets a new hour moves the file and
                 --  leaves the envelope, and the bucket is the truth.
                 and then Partition_Matches_Envelope (Partition, Envelope);
               if In_Place then
                  null;
               elsif Item.Entry_State = Stabbypossum_Spool_Helpers.V2_Terminal then
                  Retain ("validate-terminal-control", "invalid-envelope-or-path");
               else
                  Move_To_Terminal (Item);
               end if;
            end;
         end if;
      exception
         when Retained_Item =>
            null;
         when Error : others =>
            Log_Residual (To_String (Item.Path), "repair-control",
                          Ada.Exceptions.Exception_Name (Error));
      end Repair;
   begin
      --  First every folder is listed whole.  Nothing is changed while a
      --  partial NFS view could still be mistaken for the whole tree.
      for Entry_State in V2_State loop
         if not Scan_State (Entry_State) then
            Scan_Valid := False;
         end if;
      end loop;
      if not Scan_Valid then
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.repair", Event => "partition-unreadable",
            Reason => "spool-folder-not-fully-listed",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-c0f86a18-b6a0-4cbb-a0ed-fad2d3e00fda",
            Extra => Stabbypossum_Log.Field ("partition", To_String (Partition.Name))
              & Stabbypossum_Log.Field ("retry", "next-startup"),
            Required_Fields => "partition,retry");
         return;
      end if;
      for Item of Entries loop
         Repair (Item);
      end loop;
      for Item of Containers loop
         Remove_Empty_Container (To_String (Item.Path));
      end loop;
   exception
      when Error : others =>
         Log_Residual (To_String (Partition.Root), "repair-partition",
                       Ada.Exceptions.Exception_Name (Error));
   end Repair_Partition;

   procedure Normalize_Layout
     (Base       : String;
      Generation : String;
      Now_Us     : V2_Timestamp)
   is
      Root : constant String := Join (Base, "spool");

      procedure Normalize_One
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         pragma Unreferenced (Path);
         Handle : Partition_Handle;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Partition (Name)
         then
            return;
         end if;
         --  Initialize is the mkdir -p: it creates every directory and
         --  shard this release expects and touches nothing else.
         if not Initialize (Base, Name, Generation, Handle) then
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.layout", Event => "normalize-failed",
               Reason => "partition-layout-not-creatable",
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-dad950af-72d6-478f-9235-519e5745455e",
               Extra => Stabbypossum_Log.Field ("partition", Name)
                 & Stabbypossum_Log.Field ("retry", "next-startup"),
               Required_Fields => "partition,retry");
            return;
         end if;
         Sweep_Renamed_State
           (Handle, "sanitization", Stabbypossum_Spool_Helpers.V2_Ingress);
         Sweep_Renamed_State
           (Handle, "validation/pre", Stabbypossum_Spool_Helpers.V2_Validation);
         Sweep_Owner_Tree (Handle, "sanitizing", Now_Us);
         Sweep_Owner_Tree (Handle, "active", Now_Us);
         Sweep_Merged_State
           (Handle, "quarantine,failed,exhausted",
            Stabbypossum_Spool_Helpers.V2_Terminal);
         --  "deferred" is not listed here: it was the room for peers
         --  that did not answer, and its controls go into the lanes
         --  below, not into the scheduler's folder.  Only the names no
         --  live state uses belong in this list.
         Sweep_Merged_State
           (Handle, "scheduled",
            Stabbypossum_Spool_Helpers.V2_Scheduling);
         --  waiting -> scheduling: same shape, same meaning, new name.
         --  Without this an upgraded instance would stop seeing every
         --  payload whose hour had not yet come.
         Sweep_Merged_State
           (Handle, "waiting",
            Stabbypossum_Spool_Helpers.V2_Scheduling);
         --  The door before it had lanes.  This runs before the spool
         --  starts, so what lands in a lane's folder is drained by the
         --  lane's worker as legacy.
         Sweep_Into_Lanes (Handle, "egress", Waiting => False);
         Sweep_Into_Lanes (Handle, "deferred", Waiting => True);
         Bring_Outbound_Due (Handle, Now_Us);
         --  Last, once every old folder has been drained into its new one.
         Repair_Partition (Handle, Now_Us);
      exception
         when Failure : others =>
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.layout", Event => "normalize-failed",
               Reason => Ada.Exceptions.Exception_Name (Failure),
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-dad950af-72d6-478f-9235-519e5745455e",
               Extra => Stabbypossum_Log.Field ("partition", Name)
                 & Stabbypossum_Log.Field ("retry", "next-startup"),
               Required_Fields => "partition,retry");
      end Normalize_One;

      Scanned : Boolean;
   begin
      if not Ada.Directories.Exists (Root) then
         return;
      end if;
      Scanned := Stabbypossum_FS.Scan_Immediate_Entries_Under
        (Root, Normalize_One'Access);
      if not Scanned then
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.layout", Event => "normalize-incomplete",
            Reason => "spool-root-unreadable",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-e8b2f7d2-e76a-4d94-8b39-9d5bc41059e4",
            Extra => Stabbypossum_Log.Field ("path", Root)
              & Stabbypossum_Log.Field ("retry", "next-startup"),
            Required_Fields => "path,retry");
      end if;
   exception
      when others =>
         null;
   end Normalize_Layout;

   procedure Move_Old_Door_Into_Lanes
     (Base       : String;
      Generation : String)
   is
      Root : constant String := Join (Base, "spool");

      procedure One
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         Handle : Partition_Handle;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Directory
           or else not Stabbypossum_Spool_Helpers.Valid_V2_Partition (Name)
           or else not (Ada.Directories.Exists (Join (Path, "egress"))
                        or else Ada.Directories.Exists (Join (Path, "deferred")))
         then
            return;
         end if;
         if not Initialize (Base, Name, Generation, Handle) then
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.recovery", Event => "lane-move-failed",
               Reason => "partition-layout-not-creatable",
               File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
               Site => "xulf-2f7c5a90-6d14-4e83-b9a2-8c1e3d5f7b06",
               Extra => Stabbypossum_Log.Field ("partition", Name)
                 & Stabbypossum_Log.Field ("retry", "next-sweep"),
               Required_Fields => "partition,retry");
            return;
         end if;
         --  Once the lanes are in memory a lane's folder is listed once,
         --  at its worker's start: what the old door still holds then
         --  waits for the next start, where the sweep above runs before
         --  the lanes list their folders.
         if Memory_Active then
            if Ada.Directories.Exists (Join (Path, "egress")) then
               Stabbypossum_Log.Warn_XULF
                 (Context => "spool-v2.recovery", Event => "old-door-left",
                  Reason => "lanes-in-memory",
                  File => "src/storage/stabbypossum_spool_io-v2.adb",
                  Line => 26,
                  Site => "xulf-1d9e5a72-6b30-4f84-a2c7-8e4f0b6d3a19",
                  Extra => Stabbypossum_Log.Field ("partition", Name)
                    & Stabbypossum_Log.Field ("retry", "next-startup"),
                  Required_Fields => "partition,retry");
            end if;
         else
            Sweep_Into_Lanes (Handle, "egress", Waiting => False);
         end if;
         Sweep_Into_Lanes (Handle, "deferred", Waiting => True);
      end One;
   begin
      if Ada.Directories.Exists (Root)
        and then not Stabbypossum_FS.Scan_Immediate_Entries_Under
          (Root, One'Access)
      then
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.recovery", Event => "lane-move-failed",
            Reason => "spool-root-unreadable",
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-6a0d3e81-c52b-47f9-8e14-b3f97a2c0d65",
            Extra => Stabbypossum_Log.Field ("path", Root)
              & Stabbypossum_Log.Field ("retry", "next-sweep"),
            Required_Fields => "path,retry");
      end if;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.recovery", Event => "lane-move-failed",
            Reason => Ada.Exceptions.Exception_Name (Error),
            File => "src/storage/stabbypossum_spool_io-v2.adb", Line => 1,
            Site => "xulf-6a0d3e81-c52b-47f9-8e14-b3f97a2c0d65",
            Extra => Stabbypossum_Log.Field ("path", Root)
              & Stabbypossum_Log.Field ("retry", "next-sweep"),
            Required_Fields => "path,retry");
   end Move_Old_Door_Into_Lanes;

   function Lifecycle_Test (Base : String) return Boolean is
      Generation : constant String := "1788361234567800-000";
      User_Partition : constant String :=
        Stabbypossum_Spool_Helpers.V2_User_Partition ("phase-two");
      Partition : Partition_Handle;
      Job : Physical_Job;
      Due : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
        1_788_361_234_567_890;

      --  A publication lands in tmp; the tmp thread's one move takes it
      --  to the state the producer named.  Both, as the server does them.
      function Enter
        (Queue_ID : String;
         Due_Us   : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Target   : V2_State;
         Reason   : V2_Reason;
         Value    : String;
         Job      : out Physical_Job) return Boolean is
      begin
         return Publish (Partition, Queue_ID, Due_Us, Target, Reason, Value, Job)
           and then Move (Partition, Job, Target, Reason, Due_Us);
      end Enter;
   begin
      if not Initialize (Base, User_Partition, Generation, Partition)
        or else not Enter
          ("1788361234567890-02F", Due,
           Stabbypossum_Spool_Helpers.V2_Ingress,
           Stabbypossum_Spool_Helpers.V2_Publish_Untrusted,
           "{""form"":""acquired""}", Job)
        or else not Replace
          (Partition, Job, "{""form"":""canonical""}")
        or else not Move
          (Partition, Job, Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Sanitize_Validation, Due)
        or else not Move
          (Partition, Job, Stabbypossum_Spool_Helpers.V2_Ready,
           Stabbypossum_Spool_Helpers.V2_Validate_Passed, Due)
      then
         return False;
      end if;

      --  Written here, so canonical: validation first, then the wait.
      if not Enter
        ("1788361234567891-030", Due,
         Stabbypossum_Spool_Helpers.V2_Validation,
         Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Scheduled,
         "{""job"":""scheduled""}", Job)
        or else not Move
          (Partition, Job, Stabbypossum_Spool_Helpers.V2_Scheduling,
           Stabbypossum_Spool_Helpers.V2_Validate_Scheduled, Due)
        or else not Move
          (Partition, Job, Stabbypossum_Spool_Helpers.V2_Scheduling,
           Stabbypossum_Spool_Helpers.V2_Work_Transient, Due + 60_000_000)
        or else not Move
          (Partition, Job, Stabbypossum_Spool_Helpers.V2_Terminal,
           Stabbypossum_Spool_Helpers.V2_Work_Permanent, Due)
      then
         return False;
      end if;

      if not Enter
        ("1788361234567892-031", Due,
         Stabbypossum_Spool_Helpers.V2_Validation,
         Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready,
         "{""job"":""exhausted""}", Job)
        or else not Move
          (Partition, Job, Stabbypossum_Spool_Helpers.V2_Ready,
           Stabbypossum_Spool_Helpers.V2_Validate_Passed, Due)
        or else not Move
          (Partition, Job, Stabbypossum_Spool_Helpers.V2_Terminal,
           Stabbypossum_Spool_Helpers.V2_Work_Exhausted, Due)
      then
         return False;
      end if;

      return Enter
        ("1788361234567893-032", Due,
         Stabbypossum_Spool_Helpers.V2_Ingress,
         Stabbypossum_Spool_Helpers.V2_Publish_Untrusted,
         "{""job"":""invalid""}", Job)
        and then Move
          (Partition, Job, Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Sanitize_Validation, Due);
   exception
      when others =>
         return False;
   end Lifecycle_Test;

   function Fault_Matrix_Test (Base : String) return Boolean is
      Generation : constant String := "1788361234567801-000";
      Partition_Name : constant String :=
        Stabbypossum_Spool_Helpers.V2_User_Partition ("phase-two-faults");
      Partition : Partition_Handle;
      Due : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
        1_788_361_234_568_000;
      type Fault_Case is record
         Point      : Stabbypossum_FS_Test_Hooks.Fault_Point;
         Occurrence : Positive;
      end record;
      type Fault_Case_Array is array (Positive range <>) of Fault_Case;
      Write_Cases : constant Fault_Case_Array :=
        [(Stabbypossum_FS_Test_Hooks.Before_Create, 1),
         (Stabbypossum_FS_Test_Hooks.After_Create, 1),
         (Stabbypossum_FS_Test_Hooks.Before_Write, 1),
         (Stabbypossum_FS_Test_Hooks.After_Write, 1),
         (Stabbypossum_FS_Test_Hooks.Before_File_Sync, 1),
         (Stabbypossum_FS_Test_Hooks.After_File_Sync, 1),
         (Stabbypossum_FS_Test_Hooks.Before_File_Sync, 2),
         (Stabbypossum_FS_Test_Hooks.After_File_Sync, 2),
         (Stabbypossum_FS_Test_Hooks.Before_Rename, 1),
         (Stabbypossum_FS_Test_Hooks.After_Rename, 1),
         (Stabbypossum_FS_Test_Hooks.Before_Directory_Sync, 1),
         (Stabbypossum_FS_Test_Hooks.After_Directory_Sync, 1)];
      Rename_Cases : constant Fault_Case_Array :=
        [(Stabbypossum_FS_Test_Hooks.Before_Rename, 1),
         (Stabbypossum_FS_Test_Hooks.After_Rename, 1),
         (Stabbypossum_FS_Test_Hooks.Before_File_Sync, 1),
         (Stabbypossum_FS_Test_Hooks.After_File_Sync, 1),
         (Stabbypossum_FS_Test_Hooks.Before_Directory_Sync, 1),
         (Stabbypossum_FS_Test_Hooks.After_Directory_Sync, 1),
         (Stabbypossum_FS_Test_Hooks.Before_Directory_Sync, 2),
         (Stabbypossum_FS_Test_Hooks.After_Directory_Sync, 2)];
      Unlink_Cases : constant Fault_Case_Array :=
        [(Stabbypossum_FS_Test_Hooks.Before_Unlink, 1),
         (Stabbypossum_FS_Test_Hooks.After_Unlink, 1),
         (Stabbypossum_FS_Test_Hooks.Before_Directory_Sync, 1),
         (Stabbypossum_FS_Test_Hooks.After_Directory_Sync, 1)];
      Status : Stabbypossum_FS.Mutation_Status;

      function Namespace_Changed (Item : Fault_Case) return Boolean is
      begin
         return Item.Point in Stabbypossum_FS_Test_Hooks.After_Rename
           | Stabbypossum_FS_Test_Hooks.Before_Directory_Sync
           | Stabbypossum_FS_Test_Hooks.After_Directory_Sync
           or else
             (Item.Point in Stabbypossum_FS_Test_Hooks.Before_File_Sync
                | Stabbypossum_FS_Test_Hooks.After_File_Sync
              and then Item.Occurrence = 2);
      end Namespace_Changed;

      function Clean_File (Path : String) return Boolean is
      begin
         case Stabbypossum_FS.Probe_Path_Under (Base, Path) is
            when Stabbypossum_FS.Probe_Missing =>
               return True;
            when Stabbypossum_FS.Probe_Indeterminate =>
               return False;
            when Stabbypossum_FS.Probe_Present =>
               null;
         end case;
         Stabbypossum_FS.Durable_Unlink_Spool_File_Under
           (Base, Path, Status);
         return Status = Stabbypossum_FS.Mutation_Succeeded;
      end Clean_File;

      function Is_Present (Path : String) return Boolean is
        (Stabbypossum_FS.Probe_Path_Under (Base, Path) =
           Stabbypossum_FS.Probe_Present);

      function Is_Missing (Path : String) return Boolean is
        (Stabbypossum_FS.Probe_Path_Under (Base, Path) =
           Stabbypossum_FS.Probe_Missing);
   begin
      if not Initialize (Base, Partition_Name, Generation, Partition) then
         return False;
      end if;

      --  A publication write has two file-sync boundaries: one before the
      --  namespace mutation and one after it.  The second is deliberately
      --  injected separately because its failure is NFS-ambiguous.
      for Index in Write_Cases'Range loop
         declare
            Queue_ID : constant String :=
              Stabbypossum_Spool_Helpers.V2_Queue_ID
                (Stabbypossum_Spool_Helpers.V2_Timestamp
                   (Due + Long_Long_Integer (Index)),
                 0);
            Path : constant String := Queue_Path
              (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Queue_ID, Due);
            Tmp : constant String := Path & ".new.tmp";
         begin
            Stabbypossum_FS_Test_Hooks.Arm
              (Write_Cases (Index).Point, Write_Cases (Index).Occurrence);
            Stabbypossum_FS.Write_Durable_New_Spool_File_Under
              (Base, Path, "fault-matrix", Status);
            Stabbypossum_FS_Test_Hooks.Reset;
            if
              (Namespace_Changed (Write_Cases (Index))
               and then
                 (Status /= Stabbypossum_FS.Ambiguous_Result
                  or else not Is_Present (Path)))
              or else
                (not Namespace_Changed (Write_Cases (Index))
                 and then Status /= Stabbypossum_FS.IO_Failure)
            then
               return False;
            end if;
            if not Clean_File (Path) or else not Clean_File (Tmp) then
               return False;
            end if;
         end;
      end loop;

      --  Exact replacement has the same before/after matrix and must preserve
      --  either the complete old file or the complete new file.
      for Index in Write_Cases'Range loop
         declare
            Queue_ID : constant String :=
              Stabbypossum_Spool_Helpers.V2_Queue_ID
                (Stabbypossum_Spool_Helpers.V2_Timestamp
                   (Due + 100 + Long_Long_Integer (Index)),
                 0);
            Path : constant String := Queue_Path
              (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Queue_ID, Due);
            Tmp : constant String :=
              Path & "." & Generation & ".replace.tmp";
         begin
            Stabbypossum_FS.Write_Durable_New_Spool_File_Under
              (Base, Path, "old", Status);
            if Status /= Stabbypossum_FS.Mutation_Succeeded then
               return False;
            end if;
            Stabbypossum_FS_Test_Hooks.Arm
              (Write_Cases (Index).Point, Write_Cases (Index).Occurrence);
            Stabbypossum_FS.Durable_Replace_Exact_Spool_File_Under
              (Base, Path, Generation, "new", Status);
            Stabbypossum_FS_Test_Hooks.Reset;
            if
              (Namespace_Changed (Write_Cases (Index))
               and then
                 (Status /= Stabbypossum_FS.Ambiguous_Result
                  or else Stabbypossum_FS.Read_Text_File_Under (Base, Path) /=
                    "new"))
              or else
                (not Namespace_Changed (Write_Cases (Index))
                 and then
                   (Status /= Stabbypossum_FS.IO_Failure
                    or else Stabbypossum_FS.Read_Text_File_Under (Base, Path) /=
                      "old"))
              or else not Clean_File (Path)
              or else not Clean_File (Tmp)
            then
               return False;
            end if;
         end;
      end loop;

      --  Cross-directory state moves synchronize both parent directories.
      for Index in Rename_Cases'Range loop
         declare
            Source_ID : constant String :=
              Stabbypossum_Spool_Helpers.V2_Queue_ID
                (Stabbypossum_Spool_Helpers.V2_Timestamp
                   (Due + 200 + Long_Long_Integer (Index)),
                 0);
            Source : constant String := Queue_Path
              (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Source_ID, Due);
            Target : constant String := Queue_Path
              (Partition, Stabbypossum_Spool_Helpers.V2_Ready, Source_ID, Due);
         begin
            Stabbypossum_FS.Write_Durable_New_Spool_File_Under
              (Base, Source, "rename", Status);
            if Status /= Stabbypossum_FS.Mutation_Succeeded then
               return False;
            end if;
            Stabbypossum_FS_Test_Hooks.Arm
              (Rename_Cases (Index).Point, Rename_Cases (Index).Occurrence);
            Stabbypossum_FS.Durable_Rename_No_Replace_Under
              (Base, Source, Target, Status);
            Stabbypossum_FS_Test_Hooks.Reset;
            if
              (Rename_Cases (Index).Point =
                 Stabbypossum_FS_Test_Hooks.Before_Rename
               and then
                 (Status /= Stabbypossum_FS.IO_Failure
                  or else not Is_Present (Source)
                  or else not Is_Missing (Target)))
              or else
                (Rename_Cases (Index).Point /=
                   Stabbypossum_FS_Test_Hooks.Before_Rename
                 and then
                   (Status /= Stabbypossum_FS.Ambiguous_Result
                    or else not Is_Missing (Source)
                    or else not Is_Present (Target)))
              or else not Clean_File (Source)
              or else not Clean_File (Target)
            then
               return False;
            end if;
         end;
      end loop;

      --  Unlink failures before removal retain the authoritative file;
      --  failures at or after removal are explicit ambiguous outcomes.
      for Index in Unlink_Cases'Range loop
         declare
            Queue_ID : constant String :=
              Stabbypossum_Spool_Helpers.V2_Queue_ID
                (Stabbypossum_Spool_Helpers.V2_Timestamp
                   (Due + 300 + Long_Long_Integer (Index)),
                 0);
            Path : constant String := Queue_Path
              (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Queue_ID, Due);
         begin
            Stabbypossum_FS.Write_Durable_New_Spool_File_Under
              (Base, Path, "unlink", Status);
            if Status /= Stabbypossum_FS.Mutation_Succeeded then
               return False;
            end if;
            Stabbypossum_FS_Test_Hooks.Arm
              (Unlink_Cases (Index).Point, Unlink_Cases (Index).Occurrence);
            Stabbypossum_FS.Durable_Unlink_Spool_File_Under
              (Base, Path, Status);
            Stabbypossum_FS_Test_Hooks.Reset;
            if
              (Unlink_Cases (Index).Point =
                 Stabbypossum_FS_Test_Hooks.Before_Unlink
               and then
                 (Status /= Stabbypossum_FS.IO_Failure
                  or else not Is_Present (Path)))
              or else
                (Unlink_Cases (Index).Point /=
                   Stabbypossum_FS_Test_Hooks.Before_Unlink
                 and then
                   (Status /= Stabbypossum_FS.Ambiguous_Result
                    or else not Is_Missing (Path)))
              or else not Clean_File (Path)
            then
               return False;
            end if;
         end;
      end loop;

      --  Directory creation is separately injected; these are valid empty
      --  scheduled buckets and remain useful for mode inspection.
      declare
         Scheduled : constant String :=
           State_Root (Partition, Stabbypossum_Spool_Helpers.V2_Scheduling);
         Buckets : constant array (Positive range <>) of String (1 .. 14) :=
           ["20990101T0001Z", "20990101T0002Z",
            "20990101T0003Z", "20990101T0004Z"];
         Directory_Cases : constant Fault_Case_Array :=
           [(Stabbypossum_FS_Test_Hooks.Before_Create, 1),
            (Stabbypossum_FS_Test_Hooks.After_Create, 1),
            (Stabbypossum_FS_Test_Hooks.Before_Directory_Sync, 1),
            (Stabbypossum_FS_Test_Hooks.After_Directory_Sync, 1)];
      begin
         for Index in Directory_Cases'Range loop
            declare
               Path : constant String := Join (Scheduled, Buckets (Index));
            begin
               Stabbypossum_FS_Test_Hooks.Arm
                 (Directory_Cases (Index).Point,
                  Directory_Cases (Index).Occurrence);
               Stabbypossum_FS.Durable_Create_Spool_Path_Under
                 (Base, Path, Status);
               Stabbypossum_FS_Test_Hooks.Reset;
               if
                 (Directory_Cases (Index).Point =
                    Stabbypossum_FS_Test_Hooks.Before_Create
                  and then
                    (Status /= Stabbypossum_FS.IO_Failure
                     or else not Is_Missing (Path)))
                 or else
                   (Directory_Cases (Index).Point /=
                      Stabbypossum_FS_Test_Hooks.Before_Create
                    and then
                      (Status /= Stabbypossum_FS.Ambiguous_Result
                       or else not Is_Present (Path)))
               then
                  return False;
               end if;
            end;
         end loop;
      end;

      --  Closed status classification and no-overwrite behavior.
      declare
         Source_ID : constant String := "1788361234569800-000";
         Target_ID : constant String := "1788361234569801-000";
         Missing_ID : constant String := "1788361234569802-000";
         Source : constant String := Queue_Path
           (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Source_ID, Due);
         Target : constant String := Queue_Path
           (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Target_ID, Due);
         Missing : constant String := Queue_Path
           (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Missing_ID, Due);
      begin
         Stabbypossum_FS.Write_Durable_New_Spool_File_Under
           (Base, Source, "rename", Status);
         if Status /= Stabbypossum_FS.Mutation_Succeeded then
            return False;
         end if;
         Stabbypossum_FS.Write_Durable_New_Spool_File_Under
           (Base, Target, "target", Status);
         if Status /= Stabbypossum_FS.Mutation_Succeeded then
            return False;
         end if;
         Stabbypossum_FS.Durable_Rename_No_Replace_Under
           (Base, Source, Target, Status);
         if Status /= Stabbypossum_FS.Target_Exists
           or else Stabbypossum_FS.Read_Text_File_Under (Base, Source) /= "rename"
           or else Stabbypossum_FS.Read_Text_File_Under (Base, Target) /= "target"
         then
            return False;
         end if;

         Stabbypossum_FS.Write_Durable_New_Spool_File_Under
           (Base, Target, "overwrite", Status);
         if Status /= Stabbypossum_FS.Target_Exists
           or else Stabbypossum_FS.Read_Text_File_Under (Base, Target) /= "target"
         then
            return False;
         end if;
         Stabbypossum_FS.Durable_Replace_Exact_Spool_File_Under
           (Base, Missing, Generation, "replacement", Status);
         if Status /= Stabbypossum_FS.Source_Missing then
            return False;
         end if;
         Stabbypossum_FS.Durable_Unlink_Spool_File_Under
           (Base, Missing, Status);
         if Status /= Stabbypossum_FS.Source_Missing then
            return False;
         end if;
         Stabbypossum_FS.Write_Durable_New_Spool_File_Under
           (Base, Join (Base, "outside-v2"), "invalid", Status);
         if Status /= Stabbypossum_FS.Invalid_Path
           or else not Clean_File (Source)
           or else not Clean_File (Target)
         then
            return False;
         end if;
      end;
      return True;
   exception
      when others =>
         Stabbypossum_FS_Test_Hooks.Reset;
         return False;
   end Fault_Matrix_Test;

   function Shared_Disk_Test (Base : String) return Boolean is
      Generation : constant String := "1788361234567802-000";
      Name : constant String :=
        Stabbypossum_Spool_Helpers.V2_User_Partition ("phase-two-registry");
      Due : constant V2_Timestamp := 1_788_361_234_569_000;
      First_ID : constant String := "1788361234569000-001";
      Fault_ID : constant String := "1788361234569001-001";
      Logical_ID : constant String (1 .. 64) := (others => 'a');
      First, Sibling : Partition_Handle;
      Open_Result : Open_Status;
      Publish_Result : Publish_Status;
      Claim_Result : Claim_Status;
      Transition_Result : Transition_Status;
      Job : Physical_Job;
   begin
      --  Two handles on one partition share nothing but the disk: what
      --  the first writes, the second reads there.
      Open_Partition (Base, Name, Generation, First, Open_Result);
      if Open_Result /= Partition_Opened then
         return False;
      end if;
      if not Publish
          (First, First_ID, Due, Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready,
           "{""registry"":""ready""}", Job)
        or else not Move
          (First, Job, Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready, Due)
        or else not Move
          (First, Job, Stabbypossum_Spool_Helpers.V2_Ready,
           Stabbypossum_Spool_Helpers.V2_Validate_Passed, Due)
      then
         return False;
      end if;
      --  Taken as a publication takes it, then named: the name is
      --  written only over the publication's own pending marker.
      declare
         Decision : Stabbypossum_Spool_Helpers.V2_Logical_Decision;
         use type Stabbypossum_Spool_Helpers.V2_Logical_Decision;
      begin
         Reserve_Logical_Publication (First, Logical_ID, Decision);
         if Decision /= Stabbypossum_Spool_Helpers.V2_Logical_Available then
            return False;
         end if;
      end;
      Register_Logical_Publication
        (First, Logical_ID, Stabbypossum_Spool_Helpers.V2_Logical_Live,
         First_ID);

      --  The second handle is a thread's: attached, nothing created.
      Attach_Partition (Base, Name, Generation, Sibling, Open_Result);
      if Open_Result /= Partition_Opened
        or else Logical_Presence (Sibling, Logical_ID) /=
          Stabbypossum_Spool_Helpers.V2_Logical_Live
      then
         return False;
      end if;
      Claim (Sibling, Stabbypossum_Spool_Helpers.V2_Ready, Due,
             Claim_Result, Job);
      if Claim_Result /= Control_Claimed
        or else Queue_ID (Job) /= First_ID
      then
         return False;
      end if;
      Move_Claimed
        (Sibling, Job, Stabbypossum_Spool_Helpers.V2_Delivered,
         Stabbypossum_Spool_Helpers.V2_Delivery_Delivered, Due,
         Transition_Result);
      if Transition_Result /= Transition_Succeeded then
         return False;
      end if;
      Register_Logical_Publication
        (Sibling, Logical_ID, Stabbypossum_Spool_Helpers.V2_Logical_Absent,
         First_ID);

      --  A rename whose outcome the filesystem did not confirm is never
      --  an uncertain answer: the disk says the control entered tmp, so
      --  it was published, and both handles keep working.
      Stabbypossum_FS_Test_Hooks.Arm
        (Stabbypossum_FS_Test_Hooks.After_Rename, 2);
      Publish_Control
        (First, Fault_ID, Due + 1, Stabbypossum_Spool_Helpers.V2_Validation,
         Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready,
         "{""registry"":""unconfirmed""}", Publish_Result);
      Stabbypossum_FS_Test_Hooks.Reset;
      return Publish_Result = Control_Published
        and then Stabbypossum_FS.Exists
          (Queue_Path (First, Stabbypossum_Spool_Helpers.V2_Tmp, Fault_ID, Due + 1))
        and then Is_Open (First)
        and then Is_Open (Sibling);
   exception
      when others =>
         Stabbypossum_FS_Test_Hooks.Reset;
         return False;
   end Shared_Disk_Test;

   --  What a stopped process leaves is put back at the next start: a
   --  staging file is deleted, a payload that does not decode stops in
   --  terminal, and a well formed one stays where it is.
   function Startup_Repair_Test (Base : String) return Boolean is
      Generation : constant String := "1788361234567803-000";
      Name : constant String :=
        Stabbypossum_Spool_Helpers.V2_User_Partition ("phase-two-repair");
      Due : constant V2_Timestamp := 1_788_361_234_570_000;
      Broken_ID : constant String := "1788361234570000-001";
      Handle : Partition_Handle;
      Open_Result : Open_Status;
      Status : Stabbypossum_FS.Mutation_Status;
      Broken : Unbounded_String;
      Remnant : Unbounded_String;
   begin
      Open_Partition (Base, Name, Generation, Handle, Open_Result);
      if Open_Result /= Partition_Opened
        or else not Ensure_State_Leaf
          (Handle, Stabbypossum_Spool_Helpers.V2_Scheduling, Due)
      then
         return False;
      end if;
      Broken := To_Unbounded_String
        (Queue_Path (Handle, Stabbypossum_Spool_Helpers.V2_Scheduling,
                     Broken_ID, Due));
      Remnant := To_Unbounded_String
        (Queue_Path (Handle, Stabbypossum_Spool_Helpers.V2_Tmp,
                     "1788361234570001-001", Due) & ".new.tmp");
      Stabbypossum_FS.Write_Durable_New_Spool_File_Under
        (Base, To_String (Broken), "not a payload", Status);
      if Status /= Stabbypossum_FS.Mutation_Succeeded
        or else not Stabbypossum_FS.Write_Durable_Exact_Text_File_Under
          (Base, To_String (Remnant), "half", Overwrite => False)
      then
         return False;
      end if;

      Normalize_Layout (Base, Generation, Due);

      return not Stabbypossum_FS.Exists (To_String (Remnant))
        and then not Stabbypossum_FS.Exists (To_String (Broken))
        and then Stabbypossum_FS.Exists
          (Queue_Path (Handle, Stabbypossum_Spool_Helpers.V2_Terminal,
                       Broken_ID, Due));
   exception
      when others =>
         return False;
   end Startup_Repair_Test;

   --  Without a lock of its own the spool is safe because no two writes
   --  ever name one file: four tasks publish and move a hundred controls
   --  in one partition at once, and race to create the same bucket.
   --  Every control ends in ready, once, and no staging file is left.
   function Concurrent_Test (Base : String) return Boolean is
      Generation : constant String := "1788361234567804-000";
      Name : constant String :=
        Stabbypossum_Spool_Helpers.V2_User_Partition ("phase-two-concurrent");
      Due : constant V2_Timestamp := 1_788_361_234_580_000;
      Tasks : constant := 4;
      Per_Task : constant := 25;
      type Outcome_Array is array (1 .. Tasks) of Boolean;
      Outcomes : Outcome_Array := [others => False];
      Opened : Partition_Handle;
      Open_Result : Open_Status;

      task type Worker is
         entry Start (Index : Positive);
      end Worker;

      task body Worker is
         Me : Positive;
         Handle : Partition_Handle;
         Status : Open_Status;
         Job : Physical_Job;
         OK : Boolean := True;
      begin
         accept Start (Index : Positive) do
            Me := Index;
         end Start;
         Attach_Partition (Base, Name, Generation, Handle, Status);
         OK := Status = Partition_Opened;
         for N in 1 .. Per_Task loop
            exit when not OK;
            declare
               Sequence : constant Natural := (Me - 1) * Per_Task + N;
               Hex : constant String := "0123456789ABCDEF";
               ID : constant String :=
                 "1788361234580000-"
                 & Hex (Sequence / 256 mod 16 + 1)
                 & Hex (Sequence / 16 mod 16 + 1)
                 & Hex (Sequence mod 16 + 1);
            begin
               OK := Ensure_State_Leaf
                   (Handle, Stabbypossum_Spool_Helpers.V2_Scheduling, Due)
                 and then Publish
                   (Handle, ID, Due, Stabbypossum_Spool_Helpers.V2_Validation,
                    Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready,
                    "{""concurrent"":true}", Job)
                 and then Move
                   (Handle, Job, Stabbypossum_Spool_Helpers.V2_Validation,
                    Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready, Due)
                 and then Move
                   (Handle, Job, Stabbypossum_Spool_Helpers.V2_Ready,
                    Stabbypossum_Spool_Helpers.V2_Validate_Passed, Due);
            end;
         end loop;
         Outcomes (Me) := OK;
      exception
         when others =>
            Outcomes (Me) := False;
      end Worker;

      Ready_Files : Natural := 0;
      Staging_Files : Natural := 0;

      procedure Count (Root : String) is
         procedure Visit
           (Path : String;
            Entry_Name : String;
            Kind : Stabbypossum_FS.Filesystem_Entry_Kind) is
         begin
            if Kind = Stabbypossum_FS_Helpers.Entry_Directory then
               Count (Path);
            elsif Entry_Name'Length > 4
              and then Entry_Name (Entry_Name'Last - 3 .. Entry_Name'Last)
                = ".tmp"
            then
               Staging_Files := Staging_Files + 1;
            elsif Ada.Strings.Unbounded.Index
              (To_Unbounded_String (Path), "/ready/") /= 0
            then
               Ready_Files := Ready_Files + 1;
            end if;
         end Visit;
      begin
         if not Stabbypossum_FS.Scan_Immediate_Entries_Under
           (Root, Visit'Access)
         then
            Staging_Files := Staging_Files + 1;
         end if;
      end Count;
   begin
      Open_Partition (Base, Name, Generation, Opened, Open_Result);
      if Open_Result /= Partition_Opened then
         return False;
      end if;
      declare
         Workers : array (1 .. Tasks) of Worker;
      begin
         for Index in Workers'Range loop
            Workers (Index).Start (Index);
         end loop;
      end;
      Count (To_String (Opened.Root));
      return (for all OK of Outcomes => OK)
        and then Ready_Files = Tasks * Per_Task
        and then Staging_Files = 0;
   exception
      when others =>
         return False;
   end Concurrent_Test;

   --  A step that gives a payload a new hour moves it to that minute's
   --  bucket and leaves the envelope as it was: rate holds a payload
   --  due now until an hour later.  When that hour comes the
   --  folder's thread takes it -- it is not stopped for its envelope
   --  naming another minute.
   function Bucket_Due_Test (Base : String) return Boolean is
      Generation : constant String := "1788361234567805-000";
      Name : constant String := "p-g";
      Due : constant V2_Timestamp := 1_788_361_234_590_000;
      Held : constant V2_Timestamp := Due + 3_600 * 1_000_000;
      ID : constant String := "1788361234590000-001";
      Handle : Partition_Handle;
      Open_Result : Open_Status;
      Payload : Unbounded_String;
      Encoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      Job : Physical_Job;
      Claim_Result : Claim_Status;
   begin
      Open_Partition (Base, Name, Generation, Handle, Open_Result);
      if Open_Result /= Partition_Opened then
         return False;
      end if;
      Stabbypossum_Spool_Envelope.V2.Encode_Canonical
        (State                 => Stabbypossum_Spool_Helpers.V2_Tmp,
         Queue_ID              => ID,
         Logical_ID            => "",
         Scope                 => Stabbypossum_Spool_Envelope_Helpers.Global_Scope,
         Kind                  =>
           Stabbypossum_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job,
         UID                   => "",
         Source                => Stabbypossum_Spool_Envelope_Helpers.Internal_Source,
         Verified_Key_ID       => "",
         Created_Us            => Due,
         Due_Us                => Due,
         Retry_Count           => 0,
         Sanitization_Attempts => 0,
         Last_Result           => Stabbypossum_Sanitization_Helpers.Result_None,
         Data                  => Stabbypossum_JSON.Create_Object,
         Payload               => Payload,
         Status                => Encoded);
      if Encoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK
        or else not Publish
          (Handle, ID, Due, Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready,
           To_String (Payload), Job)
        or else not Move
          (Handle, Job, Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready, Due)
        or else not Move
          (Handle, Job, Stabbypossum_Spool_Helpers.V2_Rate,
           Stabbypossum_Spool_Helpers.V2_Validate_Rate, Held)
      then
         return False;
      end if;

      Claim (Handle, Stabbypossum_Spool_Helpers.V2_Rate, Held + 1_000_000,
             Claim_Result, Job);
      return Claim_Result = Control_Claimed
        and then Queue_ID (Job) = ID
        and then Stabbypossum_FS.Exists
          (Queue_Path (Handle, Stabbypossum_Spool_Helpers.V2_Rate, ID, Held));
   exception
      when others =>
         return False;
   end Bucket_Due_Test;

   --  The folders are made at start-up and not again while the server
   --  works.  A folder removed while it runs is made again by the step
   --  that finds it missing, and the step then succeeds: a door, tmp,
   --  and a timed folder with its minute buckets.
   function Repair_On_Demand_Test (Base : String) return Boolean is
      Generation : constant String := "1788361234567806-000";
      Name : constant String :=
        Stabbypossum_Spool_Helpers.V2_User_Partition ("phase-two-heal");
      Due : constant V2_Timestamp := 1_788_361_234_600_000;
      Handle : Partition_Handle;
      Open_Result : Open_Status;
      Job : Physical_Job;
      Ready : Unbounded_String;
   begin
      Open_Partition (Base, Name, Generation, Handle, Open_Result);
      if Open_Result /= Partition_Opened then
         return False;
      end if;
      Ready := To_Unbounded_String
        (State_Root (Handle, Stabbypossum_Spool_Helpers.V2_Ready));
      Ada.Directories.Delete_Tree (To_String (Ready));
      Ada.Directories.Delete_Tree
        (State_Root (Handle, Stabbypossum_Spool_Helpers.V2_Tmp));
      Ada.Directories.Delete_Tree
        (State_Root (Handle, Stabbypossum_Spool_Helpers.V2_Scheduling));

      --  Opening a partition that is there makes nothing.
      Open_Partition (Base, Name, Generation, Handle, Open_Result);
      if Open_Result /= Partition_Opened
        or else Stabbypossum_FS.Exists (To_String (Ready))
      then
         return False;
      end if;

      --  tmp is gone: the publication makes it and is written.
      if not Publish
          (Handle, "1788361234600000-001", Due,
           Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready,
           "{""heal"":""door""}", Job)
        or else not Move
          (Handle, Job, Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready, Due)
        --  ready is gone: the move makes it and lands.
        or else not Move
          (Handle, Job, Stabbypossum_Spool_Helpers.V2_Ready,
           Stabbypossum_Spool_Helpers.V2_Validate_Passed, Due)
        or else not Stabbypossum_FS.Exists
          (Queue_Path (Handle, Stabbypossum_Spool_Helpers.V2_Ready,
                       "1788361234600000-001", Due))
      then
         return False;
      end if;

      --  scheduling is gone, its buckets with it: the folder, the bucket
      --  and its shards are made, and the control waits there.
      return Publish
          (Handle, "1788361234600001-001", Due,
           Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Scheduled,
           "{""heal"":""timed""}", Job)
        and then Move
          (Handle, Job, Stabbypossum_Spool_Helpers.V2_Validation,
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Scheduled, Due)
        and then Move
          (Handle, Job, Stabbypossum_Spool_Helpers.V2_Scheduling,
           Stabbypossum_Spool_Helpers.V2_Validate_Scheduled, Due)
        and then Stabbypossum_FS.Exists
          (Queue_Path (Handle, Stabbypossum_Spool_Helpers.V2_Scheduling,
                       "1788361234600001-001", Due));
   exception
      when others =>
         return False;
   end Repair_On_Demand_Test;

   function Run_Phase_Two_Selftest (Base : String) return Boolean is
   begin
      return Lifecycle_Test (Base)
        and then Repair_On_Demand_Test (Base)
        and then Fault_Matrix_Test (Base)
        and then Shared_Disk_Test (Base)
        and then Startup_Repair_Test (Base)
        and then Concurrent_Test (Base)
        and then Bucket_Due_Test (Base);
   exception
      when others =>
         Stabbypossum_FS_Test_Hooks.Reset;
         return False;
   end Run_Phase_Two_Selftest;
end Stabbypossum_Spool_IO.V2;
