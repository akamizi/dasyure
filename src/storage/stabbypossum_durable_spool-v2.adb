with Stabbypossum_Sanitization_Helpers;
with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Task_Attributes;
with GNAT.SHA256;


with Stabbypossum_Log;

package body Stabbypossum_Durable_Spool.V2 is
   use type Ada.Calendar.Time;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Spool_Envelope.V2.Envelope_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Form;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
   use type Stabbypossum_Spool_Helpers.V2_Logical_Decision;
   use type Stabbypossum_Spool_Helpers.V2_Spool_State;
   use type Stabbypossum_Spool_Helpers.V2_Transition_Reason;
   use type Stabbypossum_Spool_IO.V2.Claim_Status;
   use type Stabbypossum_Spool_IO.V2.Open_Status;
   use type Stabbypossum_Spool_IO.V2.Publish_Status;
   use type Stabbypossum_Spool_IO.V2.Transition_Status;

   function Publication_Name (Status : Publication_Status) return String is
   begin
      case Status is
         when Published             => return "published";
         when Already_Present       => return "already-present";
         when Previously_Quarantined => return "previously-quarantined";
         when Invalid_Input         => return "invalid-input";
         when Too_Large             => return "too-large";
         when Admission_Source_Full => return "admission-source-full";
         when Admission_Global_Full => return "admission-global-full";
         when IO_Failure            => return "io-failure";
         when Ambiguous_IO          => return "ambiguous-io";
         when Try_Again             => return "try-again";
         when Spool_Starting        => return "spool-starting";
      end case;
   end Publication_Name;

   procedure Log_Publication
     (Queue      : Queue_Handle;
      Queue_ID   : String;
      Logical_ID : String;
      Kind       : String;
      Source     : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      Target     : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Byte_Count : Natural;
      Status     : Publication_Status;
      Reason     : String;
      Retry_Count : Natural := 0;
      Envelope_Result : String := "n/a")
   is
   begin
      Stabbypossum_Log.Debug_XULF
        (Context => "spool-v2.publisher",
         Event   => "publication-result",
         Reason  => Reason,
         File    => "src/storage/stabbypossum_durable_spool-v2.adb",
         Line    => 65,
         Site    => "xulf-37182a2d-0655-489e-93e1-94736a7f4c23",
         Extra   =>
           Stabbypossum_Log.Field ("action", "publish")
           & Stabbypossum_Log.Field
             ("partition", Stabbypossum_Spool_IO.V2.Partition_Name
                (Queue.Partition))
           & Stabbypossum_Log.Field
             ("scope", Stabbypossum_Spool_Envelope_Helpers.Scope_Name
                (Queue.Scope))
           & Stabbypossum_Log.Field
             ("queue-id", (if Queue_ID = "" then "n/a" else Queue_ID))
           & Stabbypossum_Log.Field
             ("logical-id", (if Logical_ID = "" then "n/a" else Logical_ID))
           & Stabbypossum_Log.Field ("kind", Kind)
           & Stabbypossum_Log.Field
             ("source", Stabbypossum_Spool_Envelope_Helpers.Source_Name (Source))
           & Stabbypossum_Log.Field ("from-state", "tmp")
           & Stabbypossum_Log.Field
             ("to-state",
              Stabbypossum_Spool_Helpers.V2_State_Directory_Name (Target))
           & Stabbypossum_Log.Field
             ("generation", Stabbypossum_Spool_IO.V2.Generation
                (Queue.Partition))
           & Stabbypossum_Log.Field ("attempt-count", 0)
           & Stabbypossum_Log.Field ("retry-count", Integer (Retry_Count))
           & Stabbypossum_Log.Field ("byte-count", Integer (Byte_Count))
           & Stabbypossum_Log.Field ("result", Publication_Name (Status))
           & Stabbypossum_Log.Field ("envelope-result", Envelope_Result)
           & Stabbypossum_Log.Field
             ("retry",
              (if Status in IO_Failure | Ambiguous_IO
               | Admission_Source_Full | Admission_Global_Full
               | Try_Again | Spool_Starting
               then "true" else "false")),
         Required_Fields =>
           "action,partition,scope,queue-id,logical-id,kind,source,"
           & "from-state,to-state,generation,attempt-count,retry-count,"
           & "byte-count,result,envelope-result,retry");
   end Log_Publication;

   --  Ids are the clock and a sequence for ids taken in the same
   --  microsecond.  The two numbers are not a copy of anything on the
   --  disk: they only keep this process from handing out one id twice.
   --  An id that is already taken is refused by the disk, which never
   --  overwrites, and the publication fails and is retried.
   protected Queue_ID_Generator is
      procedure Reserve
        (Now_Us    : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Queue_ID  : out Stabbypossum_Spool_Helpers.V2_Queue_ID_String;
         Created_Us : out Stabbypossum_Spool_Helpers.V2_Timestamp;
         Success   : out Boolean);
   private
      Last_Us  : Stabbypossum_Spool_Helpers.V2_Timestamp := 0;
      Sequence : Stabbypossum_Spool_Helpers.V2_Sequence := 0;
   end Queue_ID_Generator;

   protected body Queue_ID_Generator is
      procedure Reserve
        (Now_Us    : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Queue_ID  : out Stabbypossum_Spool_Helpers.V2_Queue_ID_String;
         Created_Us : out Stabbypossum_Spool_Helpers.V2_Timestamp;
         Success   : out Boolean)
      is
         Reservation : Stabbypossum_Spool_Helpers.V2_Reservation;
      begin
         Reservation := Stabbypossum_Spool_Helpers.Reserve_V2_Queue_ID
           (Now_Us, Last_Us, Sequence);
         Success := Reservation.Valid;
         if Reservation.Valid then
            Last_Us := Reservation.Timestamp_Us;
            Sequence := Reservation.Sequence;
            Queue_ID := Stabbypossum_Spool_Helpers.V2_Queue_ID
              (Last_Us, Sequence);
            Created_Us := Last_Us;
         else
            Queue_ID := (others => '0');
            Queue_ID (17) := '-';
            Created_Us := 0;
         end if;
      end Reserve;
   end Queue_ID_Generator;

   function Current_Unix_Microseconds
     return Stabbypossum_Spool_Helpers.V2_Timestamp
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (1970, 1, 1, 0.0, Time_Zone => 0);
      Elapsed : constant Duration := Ada.Calendar.Clock - Epoch;
      Whole_Seconds : Long_Long_Integer;
      Fraction : Duration;
      Fraction_Us : Long_Long_Integer;
   begin
      if Elapsed <= 0.0 then
         return 0;
      end if;

      --  Do not multiply the complete Duration by one million.  On runtimes
      --  whose Duration is represented in nanoseconds, a contemporary Unix
      --  timestamp fits Duration but the scaled intermediate does not.  The
      --  old expression therefore raised Constraint_Error and silently
      --  returned zero for every production publication.
      Whole_Seconds := Long_Long_Integer (Elapsed);
      if Duration (Whole_Seconds) > Elapsed then
         Whole_Seconds := Whole_Seconds - 1;
      end if;
      Fraction := Elapsed - Duration (Whole_Seconds);
      Fraction_Us := Long_Long_Integer (Fraction * 1_000_000.0);
      if Duration (Fraction_Us) / 1_000_000.0 > Fraction then
         Fraction_Us := Fraction_Us - 1;
      end if;

      if Whole_Seconds >
        Long_Long_Integer (Stabbypossum_Spool_Helpers.V2_Timestamp'Last)
          / 1_000_000
      then
         return Stabbypossum_Spool_Helpers.V2_Timestamp'Last;
      end if;
      return Stabbypossum_Spool_Helpers.V2_Timestamp
        (Whole_Seconds * 1_000_000 + Fraction_Us);
   exception
      when others =>
         return 0;
   end Current_Unix_Microseconds;

   procedure Reserve_Order_Key
     (Order_Key : out Stabbypossum_Spool_Helpers.V2_Queue_ID_String;
      Success   : out Boolean)
   is
      Created_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
   begin
      Queue_ID_Generator.Reserve
        (Now_Us     => Current_Unix_Microseconds,
         Queue_ID   => Order_Key,
         Created_Us => Created_Us,
         Success    => Success);
   end Reserve_Order_Key;

   function Partition_Name
     (Scope : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
      UID   : String) return String
   is
   begin
      if Scope = Stabbypossum_Spool_Envelope_Helpers.Global_Scope
        and then UID = ""
      then
         return "p-g";
      elsif Scope = Stabbypossum_Spool_Envelope_Helpers.User_Scope
        and then Stabbypossum_Spool_Helpers.Valid_V2_UID_Bytes (UID)
      then
         return Stabbypossum_Spool_Helpers.V2_User_Partition (UID);
      end if;
      return "";
   end Partition_Name;

   procedure Open_Named_Queue
     (Base       : String;
      Name       : String;
      Scope      : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
      UID        : String;
      Generation : String;
      Now_Us     : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Queue      : out Queue_Handle;
      Status     : out Open_Status)
   is
      Open_Result : Stabbypossum_Spool_IO.V2.Open_Status;

      procedure Log_Open (Reason : String; Retry : Boolean) is
         Extra : constant String :=
           Stabbypossum_Log.Field ("action", "open-partition")
           & Stabbypossum_Log.Field
             ("partition", (if Name = "" then "n/a" else Name))
           & Stabbypossum_Log.Field
             ("scope", Stabbypossum_Spool_Envelope_Helpers.Scope_Name (Scope))
           & Stabbypossum_Log.Field ("generation", Generation)
           & Stabbypossum_Log.Field ("result", Reason)
           & Stabbypossum_Log.Field ("retry", Boolean'Image (Retry));
      begin
         if Reason = "partition-opened" then
            Stabbypossum_Log.Debug_XULF
              (Context => "spool-v2.open", Event => "partition-open-result",
               Reason => Reason,
               File => "src/storage/stabbypossum_durable_spool-v2.adb", Line => 1,
               Site => "xulf-fcc22d4e-ce5a-416a-9096-1410285f9a0e",
               Extra => Extra,
               Required_Fields => "action,partition,scope,generation,result,retry");
         else
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.open", Event => "partition-open-failed",
               Reason => Reason,
               File => "src/storage/stabbypossum_durable_spool-v2.adb", Line => 1,
               Site => "xulf-3b9e6d21-7c4a-4f85-a0d3-e12f5c8b9a47",
               Extra => Extra,
               Required_Fields => "action,partition,scope,generation,result,retry");
         end if;
      end Log_Open;
   begin
      Queue := (others => <>);
      if Name = "" then
         Status := Invalid_Queue;
         Log_Open ("invalid-partition", False);
         return;
      end if;
      Stabbypossum_Spool_IO.V2.Open_Partition
        (Base, Name, Generation, Queue.Partition, Open_Result);
      if Open_Result /= Stabbypossum_Spool_IO.V2.Partition_Opened then
         Status :=
           (if Open_Result = Stabbypossum_Spool_IO.V2.Invalid_Partition
            then Invalid_Queue else Queue_IO_Failure);
         Log_Open ("open-failed", True);
         return;
      end if;
      Queue.Scope := Scope;
      Queue.User_ID := To_Unbounded_String (UID);
      Queue.Ready := True;
      Status := Queue_Ready;
      Log_Open ("partition-opened", False);
   exception
      when others =>
         Queue := (others => <>);
         Status := Queue_IO_Failure;
         Log_Open ("exception", True);
   end Open_Named_Queue;

   procedure Open_Queue
     (Base       : String;
      Scope      : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
      UID        : String;
      Generation : String;
      Now_Us     : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Queue      : out Queue_Handle;
      Status     : out Open_Status)
   is
   begin
      Open_Named_Queue
        (Base       => Base,
         Name       => Partition_Name (Scope, UID),
         Scope      => Scope,
         UID        => UID,
         Generation => Generation,
         Now_Us     => Now_Us,
         Queue      => Queue,
         Status     => Status);
   end Open_Queue;

   procedure Open_Local_Queue
     (Base       : String;
      UID        : String;
      Timeline   : Stabbypossum_Spool_Helpers.V2_Local_Timeline;
      Generation : String;
      Now_Us     : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Queue      : out Queue_Handle;
      Status     : out Open_Status)
   is
      use type Stabbypossum_Spool_Helpers.V2_Local_Timeline;
      Scope : constant Stabbypossum_Spool_Envelope_Helpers.Queue_Scope :=
        (if Timeline = Stabbypossum_Spool_Helpers.V2_Local_Federated
         then Stabbypossum_Spool_Envelope_Helpers.Global_Scope
         else Stabbypossum_Spool_Envelope_Helpers.User_Scope);
   begin
      if (Timeline = Stabbypossum_Spool_Helpers.V2_Local_Federated
          and then UID /= "")
        or else
          (Timeline /= Stabbypossum_Spool_Helpers.V2_Local_Federated
           and then not Stabbypossum_Spool_Helpers.Valid_V2_UID_Bytes (UID))
      then
         Open_Named_Queue
           (Base       => Base,
            Name       => "",
            Scope      => Scope,
            UID        => UID,
            Generation => Generation,
            Now_Us     => Now_Us,
            Queue      => Queue,
            Status     => Status);
         return;
      end if;

      Open_Named_Queue
        (Base       => Base,
         Name       => Stabbypossum_Spool_Helpers.V2_Local_Partition
           (UID, Timeline),
         Scope      => Scope,
         UID        => UID,
         Generation => Generation,
         Now_Us     => Now_Us,
         Queue      => Queue,
         Status     => Status);
   end Open_Local_Queue;

   function Is_Ready (Queue : Queue_Handle) return Boolean is
     (Queue.Ready
      and then Stabbypossum_Spool_IO.V2.Is_Open (Queue.Partition));

   procedure Resolve_Imported_Publication
     (Queue : in out Queue_Handle;
      Logical_ID : String;
      Status : out Publication_Status)
   is
   begin
      Status := Ambiguous_IO;
      case Stabbypossum_Spool_IO.V2.Logical_Presence
        (Queue.Partition, Logical_ID)
      is
         when Stabbypossum_Spool_Helpers.V2_Logical_Live =>
            Status := Already_Present;
         when Stabbypossum_Spool_Helpers.V2_Logical_Acquired_Quarantine =>
            Status := Previously_Quarantined;
         when others =>
            Status := IO_Failure;
      end case;
   exception
      when others =>
         Queue.Ready := False;
         Status := Ambiguous_IO;
   end Resolve_Imported_Publication;

   function Map_Envelope_Status
     (Status : Stabbypossum_Spool_Envelope.V2.Envelope_Status)
      return Publication_Status
   is
   begin
      if Status = Stabbypossum_Spool_Envelope.V2.Control_Too_Large then
         return Too_Large;
      elsif Status = Stabbypossum_Spool_Envelope.V2.Operational_Error then
         return IO_Failure;
      end if;
      return Invalid_Input;
   end Map_Envelope_Status;

   function Logical_Status
     (Queue      : Queue_Handle;
      Logical_ID : String) return Publication_Status
   is
      Decision : Stabbypossum_Spool_Helpers.V2_Logical_Decision;
   begin
      Stabbypossum_Spool_IO.V2.Reserve_Logical_Publication
        (Queue.Partition, Logical_ID, Decision);
      case Decision is
         when Stabbypossum_Spool_Helpers.V2_No_Logical_Identity
            | Stabbypossum_Spool_Helpers.V2_Logical_Available =>
            return Published;
         when Stabbypossum_Spool_Helpers.V2_Already_Present =>
            return Already_Present;
         when Stabbypossum_Spool_Helpers.V2_Previously_Quarantined =>
            return Previously_Quarantined;
         when Stabbypossum_Spool_Helpers.V2_Invalid_Logical_Identity =>
            return Invalid_Input;
         when Stabbypossum_Spool_Helpers.V2_Publication_In_Flight =>
            return Try_Again;
      end case;
   end Logical_Status;

   procedure Release_Logical
     (Queue      : Queue_Handle;
      Logical_ID : String) is
   begin
      Stabbypossum_Spool_IO.V2.Register_Logical_Publication
        (Queue.Partition, Logical_ID,
         Stabbypossum_Spool_Helpers.V2_Logical_Absent);
   end Release_Logical;

   procedure Reserve_ID
     (Queue_ID   : out Unbounded_String;
      Created_Us : out Stabbypossum_Spool_Helpers.V2_Timestamp;
      Success    : out Boolean)
   is
      ID : Stabbypossum_Spool_Helpers.V2_Queue_ID_String;
   begin
      Queue_ID_Generator.Reserve
        (Current_Unix_Microseconds, ID, Created_Us, Success);
      Queue_ID := (if Success then To_Unbounded_String (ID)
                   else Null_Unbounded_String);
   end Reserve_ID;

   procedure Publish_Encoded
     (Queue      : in out Queue_Handle;
      Logical_ID : String;
      Due_Us     : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Target     : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Reason     : Stabbypossum_Spool_Helpers.V2_Transition_Reason;
      Payload    : Unbounded_String;
      Queue_ID   : String;
      Status     : out Publication_Status)
   is
      Result : Stabbypossum_Spool_IO.V2.Publish_Status;
   begin
      Stabbypossum_Spool_IO.V2.Publish_Control
        (Queue.Partition, Queue_ID, Due_Us, Target, Reason,
         To_String (Payload), Result, Logical_ID);
      case Result is
         when Stabbypossum_Spool_IO.V2.Control_Published =>
            --  tmp in memory: the publication named it already, before
            --  it queued the message.  A tmp file: named here.
            if not Stabbypossum_Spool_IO.V2.Publication_Names_Identity then
               Stabbypossum_Spool_IO.V2.Register_Logical_Publication
                 (Queue.Partition, Logical_ID,
                  Stabbypossum_Spool_Helpers.V2_Logical_Live, Queue_ID);
            end if;
            Status := Published;
         when Stabbypossum_Spool_IO.V2.Control_Already_Exists =>
            --  Semantic replay was decided before reservation; this is
            --  only the id, taken on the disk.  The next try reserves
            --  another.
            Release_Logical (Queue, Logical_ID);
            Status := IO_Failure;
         when Stabbypossum_Spool_IO.V2.Admission_Source_Full =>
            Release_Logical (Queue, Logical_ID);
            Status := Admission_Source_Full;
         when Stabbypossum_Spool_IO.V2.Admission_Global_Full =>
            Release_Logical (Queue, Logical_ID);
            Status := Admission_Global_Full;
         when Stabbypossum_Spool_IO.V2.Invalid_Publication =>
            Release_Logical (Queue, Logical_ID);
            Status := Invalid_Input;
         when Stabbypossum_Spool_IO.V2.Publication_Ambiguous =>
            Queue.Ready := False;
            Status := Ambiguous_IO;
         when Stabbypossum_Spool_IO.V2.Publication_IO_Failure =>
            Release_Logical (Queue, Logical_ID);
            Status := IO_Failure;
         when Stabbypossum_Spool_IO.V2.Publication_Busy =>
            Release_Logical (Queue, Logical_ID);
            Status := Try_Again;
         when Stabbypossum_Spool_IO.V2.Publication_Starting =>
            Release_Logical (Queue, Logical_ID);
            Status := Spool_Starting;
         when Stabbypossum_Spool_IO.V2.Publication_Pending =>
            --  The message is tmp's worker's now: it settles the line and
            --  then the marker, which is left as it is here.
            Status := Try_Again;
         when Stabbypossum_Spool_IO.V2.Publication_Batched =>
            --  In this task's batch: its marker is named when its line
            --  is durable, by the batch, before the message is queued.
            Status := Published;
      end case;
   end Publish_Encoded;

   procedure Publish_Verified_Input_Raw
     (Queue           : in out Queue_Handle;
      Raw_Body        : String;
      Safe_Request    : Stabbypossum_JSON.Value;
      Content_Type    : String;
      Verified_Key_ID : String;
      Logical_ID      : String;
      Due_Us          : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Queue_ID        : out Unbounded_String;
      Status          : out Publication_Status)
   is
      Created_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Reserved : Boolean;
      Payload : Unbounded_String;
      Encoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;

      procedure Log_Current (Reason : String) is
      begin
         Log_Publication
           (Queue, To_String (Queue_ID), Logical_ID, "input",
            Stabbypossum_Spool_Envelope_Helpers.ActivityPub_HTTP_Source,
            Stabbypossum_Spool_Helpers.V2_Ingress,
            (if Payload = Null_Unbounded_String then Raw_Body'Length
             else Length (Payload)),
            Status, Reason,
            Envelope_Result =>
              (if Reason = "envelope-rejected"
               then Stabbypossum_Spool_Envelope.V2.Envelope_Status'Image (Encoded)
               else "n/a"));
      end Log_Current;
   begin
      Queue_ID := Null_Unbounded_String;
      if not Is_Ready (Queue)
        or else Stabbypossum_JSON.Kind (Safe_Request) /= Stabbypossum_JSON.Object_Value
      then
         Status := Invalid_Input;
         Log_Current ("invalid-input");
         return;
      end if;
      Status := Logical_Status (Queue, Logical_ID);
      if Status /= Published then
         Log_Current (Publication_Name (Status));
         return;
      end if;
      Reserve_ID (Queue_ID, Created_Us, Reserved);
      if not Reserved then
         Release_Logical (Queue, Logical_ID);
         Status := IO_Failure;
         Log_Current ("queue-id-unavailable");
         return;
      end if;
      Stabbypossum_Spool_Envelope.V2.Encode_Acquired
        (State                 => Stabbypossum_Spool_Helpers.V2_Ingress,
         Queue_ID              => To_String (Queue_ID),
         Logical_ID            => Logical_ID,
         Scope                 => Queue.Scope,
         UID                   => To_String (Queue.User_ID),
         Source                =>
           Stabbypossum_Spool_Envelope_Helpers.ActivityPub_HTTP_Source,
         Verified_Key_ID       => Verified_Key_ID,
         Created_Us            => Created_Us,
         Due_Us                => Due_Us,
         Sanitization_Attempts => 0,
         Last_Result           =>
           Stabbypossum_Sanitization_Helpers.Result_None,
         Content_Type          => Content_Type,
         Raw_Body              => Raw_Body,
         Request               => Safe_Request,
         Payload               => Payload,
         Status                => Encoded);
      if Encoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK then
         Release_Logical (Queue, Logical_ID);
         Status := Map_Envelope_Status (Encoded);
         Log_Current ("envelope-rejected");
         return;
      end if;
      Publish_Encoded
        (Queue, Logical_ID, Due_Us,
         Stabbypossum_Spool_Helpers.V2_Ingress,
         Stabbypossum_Spool_Helpers.V2_Publish_Untrusted,
         Payload, To_String (Queue_ID), Status);
      Log_Current (Publication_Name (Status));
   exception
      when others =>
         Queue.Ready := False;
         Status := IO_Failure;
         Log_Current ("exception");
   end Publish_Verified_Input_Raw;

   --  The job this task works now, as the parent of what it publishes
   --  (doc/spool-memory.md, "Every publication has a logical identity").
   --  Task-local: each worker says it when it takes a job.
   type Job_Context is record
      Set : Boolean := False;
      ID  : Stabbypossum_Spool_Helpers.V2_Queue_ID_String :=
        [others => '0'];
   end record;
   package Current_Job is new Ada.Task_Attributes (Job_Context, (others => <>));

   procedure Note_Current_Job (Queue_ID : String) is
   begin
      Stabbypossum_Spool_IO.V2.Settle_Open_Batch;
      if Queue_ID'Length = Stabbypossum_Spool_Helpers.V2_Queue_ID_Length then
         Current_Job.Set_Value ((Set => True, ID => Queue_ID));
      end if;
   end Note_Current_Job;

   procedure Clear_Current_Job is
   begin
      Stabbypossum_Spool_IO.V2.Settle_Open_Batch;
      Current_Job.Set_Value ((others => <>));
   end Clear_Current_Job;

   procedure Publish_Canonical_Identified
     (Queue           : in out Queue_Handle;
      Kind            : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Principal_UID   : String;
      Data            : Stabbypossum_JSON.Value;
      Logical_ID      : String;
      Due_Us          : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Source          : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      Verified_Key_ID : String;
      Queue_ID        : out Unbounded_String;
      Status          : out Publication_Status)
   is
      Created_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Reserved : Boolean;
      Payload : Unbounded_String;
      Encoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      Target : Stabbypossum_Spool_Helpers.V2_Spool_State :=
        Stabbypossum_Spool_Helpers.V2_Tmp;
      Reason : Stabbypossum_Spool_Helpers.V2_Transition_Reason;
      Now_Us : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
        Current_Unix_Microseconds;

      procedure Log_Current (Why : String) is
      begin
         Log_Publication
           (Queue, To_String (Queue_ID), Logical_ID,
            Stabbypossum_Spool_Envelope_Helpers.Kind_Name (Kind), Source,
            --  Target is still tmp until the publication decides where
            --  the control goes, and this runs on the failure paths
            --  before that.  Asking whether it is a control at all is
            --  the whole question here; the scheduler's opinion of it
            --  was never wanted.
            (if Target in Stabbypossum_Spool_Helpers.V2_Worker_Folder
             then Target else Stabbypossum_Spool_Helpers.V2_Tmp),
            Length (Payload), Status, Why);
      end Log_Current;
   begin
      Queue_ID := Null_Unbounded_String;
      if not Is_Ready (Queue)
        or else Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value
        or else Kind in Stabbypossum_Spool_Envelope_Helpers.Unknown_Job
      then
         Status := Invalid_Input;
         Log_Current ("invalid-input");
         return;
      end if;
      Status := Logical_Status (Queue, Logical_ID);
      if Status /= Published then
         Log_Current (Publication_Name (Status));
         return;
      end if;
      Reserve_ID (Queue_ID, Created_Us, Reserved);
      if not Reserved then
         Release_Logical (Queue, Logical_ID);
         Status := IO_Failure;
         Log_Current ("queue-id-unavailable");
         return;
      end if;
      --  Publication writes into tmp and stops there: the rename that
      --  used to follow is delta(tmp, sigma), and tmp has a thread that
      --  applies it.  Target is still the state the reason names --
      --  validation, for everything published -- because the
      --  transition is checked against the table, and the envelope is
      --  encoded for the state it is going to be read in.
      Reason :=
        (if Due_Us > Now_Us
         then Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Scheduled
         else Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready);
      Target := Stabbypossum_Spool_Helpers.V2_Next_State (Reason);
      Stabbypossum_Spool_Envelope.V2.Encode_Canonical
        (State                 => Target,
         Queue_ID              => To_String (Queue_ID),
         Logical_ID            => Logical_ID,
         Scope                 => Queue.Scope,
         Kind                  => Kind,
         UID                   => Principal_UID,
         Source                => Source,
         Verified_Key_ID       => Verified_Key_ID,
         Created_Us            => Created_Us,
         Due_Us                => Due_Us,
         Retry_Count           => 0,
         Sanitization_Attempts => 0,
         Last_Result           =>
           Stabbypossum_Sanitization_Helpers.Result_None,
         Data                  => Data,
         Payload               => Payload,
         Status                => Encoded);
      if Encoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK then
         Release_Logical (Queue, Logical_ID);
         Status := Map_Envelope_Status (Encoded);
         Log_Current ("envelope-rejected");
         return;
      end if;
      Publish_Encoded
        (Queue, Logical_ID, Due_Us, Target, Reason, Payload,
         To_String (Queue_ID), Status);
      Log_Current (Publication_Name (Status));
   exception
      when others =>
         Queue.Ready := False;
         Status := IO_Failure;
         Log_Current ("exception");
   end Publish_Canonical_Identified;

   procedure Publish_Canonical
     (Queue           : in out Queue_Handle;
      Kind            : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Principal_UID   : String;
      Data            : Stabbypossum_JSON.Value;
      Logical_ID      : String;
      Due_Us          : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Source          : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source :=
        Stabbypossum_Spool_Envelope_Helpers.Internal_Source;
      Verified_Key_ID : String := "";
      Queue_ID        : out Unbounded_String;
      Status          : out Publication_Status)
   is
      Parent : constant Job_Context := Current_Job.Value;
   begin
      --  Every publication of the server has an identity: one with none
      --  takes it from the job that makes it and what it is, so a parent
      --  run again while its child lives does not make it twice.
      if Logical_ID = "" and then Stabbypossum_Spool_IO.V2.In_Server_Mode then
         Publish_Canonical_Identified
           (Queue, Kind, Principal_UID, Data,
            GNAT.SHA256.Digest
              ("internal" & ASCII.NUL
               & Stabbypossum_Spool_Envelope_Helpers.Kind_Name (Kind)
               & ASCII.NUL & (if Parent.Set then Parent.ID else "")
               & ASCII.NUL & Principal_UID & ASCII.NUL
               & GNAT.SHA256.Digest (Stabbypossum_JSON.Write (Data))),
            Due_Us, Source, Verified_Key_ID, Queue_ID, Status);
      else
         Publish_Canonical_Identified
           (Queue, Kind, Principal_UID, Data, Logical_ID, Due_Us, Source,
            Verified_Key_ID, Queue_ID, Status);
      end if;
   end Publish_Canonical;

   procedure Publish_Imported_Canonical
     (Queue           : in out Queue_Handle;
      Kind            : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Principal_UID   : String;
      Data            : Stabbypossum_JSON.Value;
      Logical_ID      : String;
      Due_Us          : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Retry_Count     : Natural;
      Terminal        : Boolean;
      Verified_Key_ID : String;
      Queue_ID        : out Unbounded_String;
      Status          : out Publication_Status)
   is
      Created_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Reserved : Boolean;
      Payload : Unbounded_String;
      Encoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      Now_Us : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
        Current_Unix_Microseconds;
      Target : constant Stabbypossum_Spool_Helpers.V2_Spool_State :=
        (if Terminal then Stabbypossum_Spool_Helpers.V2_Terminal
         elsif Retry_Count > 0 or else Due_Us > Now_Us then
           Stabbypossum_Spool_Helpers.V2_Scheduling
         else Stabbypossum_Spool_Helpers.V2_Ready);
      Reason : constant Stabbypossum_Spool_Helpers.V2_Transition_Reason :=
        (if Terminal then Stabbypossum_Spool_Helpers.V2_Import_Legacy_Quarantine
         elsif Retry_Count > 0 then
           Stabbypossum_Spool_Helpers.V2_Import_Legacy_Deferred
         elsif Target = Stabbypossum_Spool_Helpers.V2_Scheduling then
           Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Scheduled
         else Stabbypossum_Spool_Helpers.V2_Publish_Trusted_Ready);

      procedure Log_Current (Why : String) is
      begin
         Log_Publication
           (Queue, To_String (Queue_ID), Logical_ID,
            Stabbypossum_Spool_Envelope_Helpers.Kind_Name (Kind),
            Stabbypossum_Spool_Envelope_Helpers.Legacy_Import_Source,
            Target, Length (Payload), Status, Why, Retry_Count);
      end Log_Current;
   begin
      Queue_ID := Null_Unbounded_String;
      if not Is_Ready (Queue)
        or else Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value
        or else Kind = Stabbypossum_Spool_Envelope_Helpers.Unknown_Job
        or else Retry_Count > Stabbypossum_Spool_Helpers.Max_Retry_Count
      then
         Status := Invalid_Input;
         Log_Current ("invalid-legacy-input");
         return;
      end if;
      Status := Logical_Status (Queue, Logical_ID);
      if Status /= Published then
         Log_Current (Publication_Name (Status));
         return;
      end if;
      Reserve_ID (Queue_ID, Created_Us, Reserved);
      if not Reserved then
         Release_Logical (Queue, Logical_ID);
         Status := IO_Failure;
         Log_Current ("queue-id-unavailable");
         return;
      end if;
      Stabbypossum_Spool_Envelope.V2.Encode_Canonical
        (State                 => Target,
         Queue_ID              => To_String (Queue_ID),
         Logical_ID            => Logical_ID,
         Scope                 => Queue.Scope,
         Kind                  => Kind,
         UID                   => Principal_UID,
         Source                =>
           Stabbypossum_Spool_Envelope_Helpers.Legacy_Import_Source,
         Verified_Key_ID       => Verified_Key_ID,
         Created_Us            => Created_Us,
         Due_Us                => Due_Us,
         Retry_Count           => Retry_Count,
         Sanitization_Attempts => 0,
         Last_Result           =>
           (if Terminal
            then Stabbypossum_Sanitization_Helpers.Business_Invalid
            else Stabbypossum_Sanitization_Helpers.Result_None),
         Data                  => Data,
         Payload               => Payload,
         Status                => Encoded);
      if Encoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK then
         Release_Logical (Queue, Logical_ID);
         Status := Map_Envelope_Status (Encoded);
         Log_Current ("legacy-envelope-rejected");
         return;
      end if;
      Publish_Encoded
        (Queue, Logical_ID, Due_Us, Target, Reason, Payload,
         To_String (Queue_ID), Status);
      Log_Current (Publication_Name (Status));
   exception
      when others =>
         Queue.Ready := False;
         Status := IO_Failure;
         Log_Current ("exception");
   end Publish_Imported_Canonical;

   function Empty_Claim return Claimed_Job is
     ((Raw => <>, Decoded => <>, Valid => False));

   procedure Claim_Next
     (Queue  : in out Queue_Handle;
      Stage  : Stabbypossum_Spool_Helpers.V2_Worker_Folder;
      Now_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Status : out Business_Claim_Status;
      Job    : out Claimed_Job)
   is
      Claim : Stabbypossum_Spool_IO.V2.Claim_Status;
      Raw : Stabbypossum_Spool_IO.V2.Physical_Job;
      Decoded : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
      Decoded_Status : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      Quarantine_Status : Completion_Status;
   begin
      Job := Empty_Claim;
      if not Is_Ready (Queue) then
         Status := Spool_IO_Failure;
         return;
      end if;
      Stabbypossum_Spool_IO.V2.Claim
        (Queue.Partition, Stage, Now_Us, Claim, Raw);
      if Claim = Stabbypossum_Spool_IO.V2.No_Eligible_Control then
         Status := No_Eligible_Job;
         return;
      elsif Claim /= Stabbypossum_Spool_IO.V2.Control_Claimed then
         Status := Spool_IO_Failure;
         return;
      end if;
      Stabbypossum_Spool_Envelope.V2.Decode
        (Stabbypossum_Spool_IO.V2.Payload (Raw),
         Stabbypossum_Spool_IO.V2.State (Raw),
         Stabbypossum_Spool_IO.V2.Queue_ID (Raw), Decoded, Decoded_Status);
      if Decoded_Status /= Stabbypossum_Spool_Envelope.V2.Envelope_OK
        or else not Stabbypossum_Spool_Envelope.V2.Is_Valid (Decoded)
        or else Stabbypossum_Spool_Envelope.V2.Form (Decoded) /=
          Stabbypossum_Spool_Envelope_Helpers.Canonical_Form
      then
         Job := (Raw => Raw, Decoded => Decoded, Valid => True);
         Quarantine (Queue, Job, Now_Us, Quarantine_Status);
         Status :=
           (if Quarantine_Status = Completion_Succeeded
            then Invalid_Job_Quarantined else Spool_IO_Failure);
         return;
      end if;
      Job := (Raw => Raw, Decoded => Decoded, Valid => True);
      Note_Current_Job (Stabbypossum_Spool_IO.V2.Queue_ID (Raw));
      Status := Job_Ready;
   exception
      when others =>
         --  Raw may hold a claim: hand it back, or it stays held and
         --  the control is invisible until the process restarts.
         Stabbypossum_Spool_IO.V2.Abandon (Queue.Partition, Raw);
         Queue.Ready := False;
         Job := Empty_Claim;
         Status := Spool_IO_Failure;
   end Claim_Next;

   function Is_Claimed (Job : Claimed_Job) return Boolean is (Job.Valid);

   procedure Take_Next
     (Stage  : Stabbypossum_Spool_Helpers.V2_Worker_Folder;
      Wait   : Duration;
      Queue  : out Queue_Handle;
      Job    : out Claimed_Job;
      Status : out Business_Claim_Status)
   is
      Raw : Stabbypossum_Spool_IO.V2.Physical_Job;
      Partition : Stabbypossum_Spool_IO.V2.Partition_Handle;
      Got : Boolean;
      Decoded : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
      Decoded_Status : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      Quarantine_Status : Completion_Status;
   begin
      Job := Empty_Claim;
      Queue := (others => <>);
      Stabbypossum_Spool_IO.V2.Take (Stage, Wait, Partition, Raw, Got);
      if not Got then
         Status := No_Eligible_Job;
         return;
      end if;
      declare
         Name : constant String :=
           Stabbypossum_Spool_IO.V2.Partition_Name (Partition);
         Kind : constant Stabbypossum_Spool_Helpers.V2_Partition_Kind :=
           Stabbypossum_Spool_Helpers.Parse_V2_Partition (Name);
         use type Stabbypossum_Spool_Helpers.V2_Partition_Kind;
      begin
         Queue :=
           (Partition => Partition,
            Scope     =>
              (if Kind in Stabbypossum_Spool_Helpers.V2_Global_Work_Partition
                        | Stabbypossum_Spool_Helpers.V2_Local_Federated_Partition
               then Stabbypossum_Spool_Envelope_Helpers.Global_Scope
               elsif Kind = Stabbypossum_Spool_Helpers.V2_Invalid_Partition
               then Stabbypossum_Spool_Envelope_Helpers.Unknown_Scope
               else Stabbypossum_Spool_Envelope_Helpers.User_Scope),
            User_ID   =>
              To_Unbounded_String
                (if Kind = Stabbypossum_Spool_Helpers.V2_Invalid_Partition
                 then ""
                 else Stabbypossum_Spool_Helpers.V2_Partition_UID (Name)),
            Ready     => Stabbypossum_Spool_IO.V2.Is_Open (Partition));
      end;
      if not Is_Ready (Queue) then
         --  No step can name it; it goes back and its worker says so.
         Stabbypossum_Spool_IO.V2.Abandon (Partition, Raw);
         Status := Spool_IO_Failure;
         return;
      end if;
      Stabbypossum_Spool_Envelope.V2.Decode
        (Stabbypossum_Spool_IO.V2.Payload (Raw),
         Stabbypossum_Spool_IO.V2.State (Raw),
         Stabbypossum_Spool_IO.V2.Queue_ID (Raw), Decoded, Decoded_Status);
      Job := (Raw => Raw, Decoded => Decoded, Valid => True);
      Note_Current_Job (Stabbypossum_Spool_IO.V2.Queue_ID (Raw));
      if Decoded_Status /= Stabbypossum_Spool_Envelope.V2.Envelope_OK
        or else not Stabbypossum_Spool_Envelope.V2.Is_Valid (Decoded)
        or else Stabbypossum_Spool_Envelope.V2.Form (Decoded) /=
          Stabbypossum_Spool_Envelope_Helpers.Canonical_Form
      then
         Quarantine
           (Queue, Job, Current_Unix_Microseconds, Quarantine_Status);
         if Quarantine_Status = Completion_Succeeded then
            Status := Invalid_Job_Quarantined;
         else
            Abandon (Queue, Job);
            Status := Spool_IO_Failure;
         end if;
         return;
      end if;
      Status := Job_Ready;
   exception
      when others =>
         Abandon (Queue, Job);
         Status := Spool_IO_Failure;
   end Take_Next;

   function Partition_Name (Queue : Queue_Handle) return String is
     (Stabbypossum_Spool_IO.V2.Partition_Name (Queue.Partition));

   procedure Abandon (Queue : Queue_Handle; Job : in out Claimed_Job) is
   begin
      if Job.Valid then
         Stabbypossum_Spool_IO.V2.Abandon (Queue.Partition, Job.Raw);
      end if;
      Job.Valid := False;
   end Abandon;
   function Queue_ID (Job : Claimed_Job) return String is
     (Stabbypossum_Spool_IO.V2.Queue_ID (Job.Raw));
   function Envelope
     (Job : Claimed_Job)
      return Stabbypossum_Spool_Envelope.V2.Decoded_Envelope is (Job.Decoded);

   function Map_Completion
     (Result : Stabbypossum_Spool_IO.V2.Transition_Status)
      return Completion_Status
   is
   begin
      case Result is
         when Stabbypossum_Spool_IO.V2.Transition_Succeeded =>
            return Completion_Succeeded;
         when Stabbypossum_Spool_IO.V2.Transition_Invalid
            | Stabbypossum_Spool_IO.V2.Transition_Source_Missing
            | Stabbypossum_Spool_IO.V2.Transition_Target_Exists =>
            return Completion_Invalid;
         when Stabbypossum_Spool_IO.V2.Transition_Ambiguous =>
            return Completion_Ambiguous;
         when Stabbypossum_Spool_IO.V2.Transition_IO_Failure
            | Stabbypossum_Spool_IO.V2.Transition_Target_Full =>
            --  A full lane refuses only a room's promotion, which its own
            --  worker handles; anything else is a move to try again.
            return Completion_IO_Failure;
      end case;
   end Map_Completion;

   procedure Forget_Logical (Queue : Queue_Handle; Job : Claimed_Job) is
      Logical_ID : constant String :=
        Stabbypossum_Spool_Envelope.V2.Logical_ID (Job.Decoded);
   begin
      Stabbypossum_Spool_IO.V2.Register_Logical_Publication
        (Queue.Partition, Logical_ID,
         Stabbypossum_Spool_Helpers.V2_Logical_Absent,
         Stabbypossum_Spool_IO.V2.Queue_ID (Job.Raw));
   end Forget_Logical;

   --  The state this payload's kind names, in the lane of its
   --  destination.  delta(ready, sigma) uses it for the two cases that
   --  leave ready alive; a kind that names terminal is worked in ready
   --  and stops there.
   function Kind_State (Job : Claimed_Job)
     return Stabbypossum_Spool_Helpers.V2_Spool_State
   is
     (Stabbypossum_Spool_Envelope_Helpers.V2_State_For_Kind
        (Stabbypossum_Spool_Envelope.V2.Kind (Job.Decoded),
         Stabbypossum_Spool_Envelope.V2.Destination_Lane (Job.Decoded)));

   function Needs_Dispatch (Job : Claimed_Job) return Boolean is
     (Job.Valid
      and then Stabbypossum_Spool_IO.V2.State (Job.Raw) in
        Stabbypossum_Spool_Helpers.V2_Ready | Stabbypossum_Spool_Helpers.V2_Scheduling
      and then Kind_State (Job) in
        Stabbypossum_Spool_Helpers.V2_Egress_State
          | Stabbypossum_Spool_Helpers.V2_Local);

   --  The lane is chosen here, once, by the destination: the rename
   --  that puts a delivery at the door puts it in its lane, and nothing
   --  moves it to another.
   procedure Dispatch
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Status : out Completion_Status)
   is
      Result : Stabbypossum_Spool_IO.V2.Transition_Status;
      Lane : constant Stabbypossum_Spool_Helpers.V2_Lane :=
        Stabbypossum_Spool_Envelope.V2.Destination_Lane (Job.Decoded);
      Reason : constant Stabbypossum_Spool_Helpers.V2_Transition_Reason :=
        (case Kind_State (Job) is
           when Stabbypossum_Spool_Helpers.V2_Egress_State =>
             Stabbypossum_Spool_Helpers.V2_Dispatch_Remote,
           when Stabbypossum_Spool_Helpers.V2_Local =>
             Stabbypossum_Spool_Helpers.V2_Dispatch_Local,
           when others =>
             Stabbypossum_Spool_Helpers.V2_Work_Transient);
   begin
      if not Is_Ready (Queue) or else not Needs_Dispatch (Job) then
         Status := Completion_Invalid;
         return;
      end if;
      Stabbypossum_Spool_IO.V2.Move_Claimed
        (Queue.Partition, Job.Raw,
         Stabbypossum_Spool_Helpers.V2_Next_State (Reason, Lane), Reason,
         Stabbypossum_Spool_IO.V2.Due_Us (Job.Raw), Result);
      Status := Map_Completion (Result);
      if Status = Completion_Succeeded then
         Job.Valid := False;
      elsif Status = Completion_Ambiguous then
         --  The control is in one folder, whichever it is, and that
         --  folder's thread reads it there; the queue goes on.
         Job.Valid := False;
      end if;
   exception
      when others =>
         Queue.Ready := False;
         Job.Valid := False;
         Status := Completion_IO_Failure;
   end Dispatch;

   --  A payload whose work succeeded moves to the folder that records
   --  what happened to it, and stops there.  It is not unlinked here:
   --  the rename is what makes the outcome durable, and the deletion is
   --  a separate step taken by that folder's own thread.  Unlinking at
   --  the moment of success, which is what this used to do, means a
   --  crash between the send and the unlink sends it again.
   --
   --    egress -> sent        the other instance took it, or it was a
   --                          broadcast the instance declined: amen
   --    local  -> delivered   it is in the reader's timeline
   --    ready  -> terminal    internal work, finished, nothing to send
   procedure Finish
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Status : out Completion_Status)
   is
      Result : Stabbypossum_Spool_IO.V2.Transition_Status;
      Before : constant Claimed_Job := Job;
      From   : constant Stabbypossum_Spool_Helpers.V2_Spool_State :=
        Stabbypossum_Spool_IO.V2.State (Job.Raw);
      --  A payload whose work was to expand into one payload per
      --  destination has no destination of its own: what it carried
      --  went out in its children, which end in sent and delivered.
      --  So it ends in delivered too -- its content did reach the
      --  readers, through them.
      --
      --  It used to end in terminal, by falling through this case,
      --  which put four hundred spent parents a run into the folder an
      --  operator reads to find what broke, and kept them seven days.
      Expanded : constant Boolean :=
        Stabbypossum_Spool_Envelope_Helpers.V2_Expands
          (Stabbypossum_Spool_Envelope.V2.Kind (Job.Decoded));
      Reason : constant Stabbypossum_Spool_Helpers.V2_Transition_Reason :=
        (case From is
           when Stabbypossum_Spool_Helpers.V2_Egress_State =>
             Stabbypossum_Spool_Helpers.V2_Delivery_Sent,
           when Stabbypossum_Spool_Helpers.V2_Local =>
             Stabbypossum_Spool_Helpers.V2_Delivery_Delivered,
           when others =>
             (if Expanded
              then Stabbypossum_Spool_Helpers.V2_Delivery_Delivered
              else Stabbypossum_Spool_Helpers.V2_Work_Permanent));
   begin
      if not Is_Ready (Queue) or else not Job.Valid then
         Status := Completion_Invalid;
         return;
      end if;
      --  The final folders are filed by month, the month it ended in;
      --  a zero here put every finished payload under 197001.
      Stabbypossum_Spool_IO.V2.Move_Claimed
        (Queue.Partition, Job.Raw,
         Stabbypossum_Spool_Helpers.V2_Next_State (Reason), Reason,
         Current_Unix_Microseconds, Result);
      Status := Map_Completion (Result);
      if Status = Completion_Succeeded then
         Forget_Logical (Queue, Before);
         Job.Valid := False;
      elsif Status = Completion_Ambiguous then
         --  The control is in one folder, whichever it is, and that
         --  folder's thread reads it there; the queue goes on.
         Job.Valid := False;
      end if;
   exception
      when others =>
         Queue.Ready := False;
         Job.Valid := False;
         Status := Completion_IO_Failure;
   end Finish;

   procedure Acknowledge
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Status : out Completion_Status)
   is
      Result : Stabbypossum_Spool_IO.V2.Transition_Status;
      Before : constant Claimed_Job := Job;
   begin
      if not Is_Ready (Queue) or else not Job.Valid then
         Status := Completion_Invalid;
         return;
      end if;
      Stabbypossum_Spool_IO.V2.Acknowledge (Queue.Partition, Job.Raw, Result);
      Status := Map_Completion (Result);
      if Status = Completion_Succeeded then
         Forget_Logical (Queue, Before);
         Job.Valid := False;
      elsif Status = Completion_Ambiguous then
         --  The control is in one folder, whichever it is, and that
         --  folder's thread reads it there; the queue goes on.
         Job.Valid := False;
      end if;
   end Acknowledge;

   --  Builds the control the retry will carry.  It is written by the
   --  move itself, so a crash leaves the job where it was.
   procedure Build_Retry_Control
     (Job              : in out Claimed_Job;
      Target           : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Next_Due_Us      : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Next_Retry_Count : Natural;
      Status           : out Completion_Status;
      Output_Status    : Output_Retry_Status;
      Retry_Payload    : out Unbounded_String;
      Last_Error       : String := "")
   is
      Payload : Unbounded_String;
      Encoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      Retry_Data : Stabbypossum_JSON.Value :=
        Stabbypossum_Spool_Envelope.V2.Data (Job.Decoded);
   begin
      if Output_Status.Known then
         if Stabbypossum_Spool_Envelope.V2.Kind (Job.Decoded) /=
           Stabbypossum_Spool_Envelope_Helpers.Output_Job
         then
            Status := Completion_Invalid;
            return;
         end if;
         Stabbypossum_JSON.Set_Field (Retry_Data, "p_status", Output_Status.Code);
      end if;
      --  The envelope says where the control is going, not where a
      --  deferral used to go.  Hardcoding waiting here would have put
      --  the file in one directory and the story in another.
      Stabbypossum_Spool_Envelope.V2.Encode_Canonical
        (State                 => Target,
         Queue_ID              => Queue_ID (Job),
         Logical_ID            =>
           Stabbypossum_Spool_Envelope.V2.Logical_ID (Job.Decoded),
         Scope                 =>
           Stabbypossum_Spool_Envelope.V2.Scope (Job.Decoded),
         Kind                  =>
           Stabbypossum_Spool_Envelope.V2.Kind (Job.Decoded),
         UID                   => Stabbypossum_Spool_Envelope.V2.UID (Job.Decoded),
         Source                =>
           Stabbypossum_Spool_Envelope.V2.Source (Job.Decoded),
         Verified_Key_ID       =>
           Stabbypossum_Spool_Envelope.V2.Verified_Key_ID (Job.Decoded),
         Created_Us            =>
           Stabbypossum_Spool_Envelope.V2.Created_Us (Job.Decoded),
         Due_Us                => Next_Due_Us,
         Retry_Count           => Next_Retry_Count,
         Sanitization_Attempts =>
           Stabbypossum_Spool_Envelope.V2.Sanitization_Attempts (Job.Decoded),
         Last_Result           =>
           Stabbypossum_Sanitization_Helpers.Business_Transient,
         Data                  => Retry_Data,
         Payload               => Payload,
         Status                => Encoded,
         Last_Error            => Last_Error);
      if Encoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK then
         Status := Completion_Invalid;
         return;
      end if;
      Retry_Payload := Payload;
      Status := Completion_Succeeded;
   end Build_Retry_Control;

   procedure Defer
     (Queue            : in out Queue_Handle;
      Job              : in out Claimed_Job;
      Next_Due_Us      : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Next_Retry_Count : Natural;
      Status           : out Completion_Status;
      Output_Status    : Output_Retry_Status := (False, 0);
      Remote           : Boolean := False;
      Last_Error       : String := "")
   is
      Result : Stabbypossum_Spool_IO.V2.Transition_Status;
      Retry_Payload : Unbounded_String;
      --  A control waits where its failure belongs: a peer that will
      --  not answer among the unreachable peers, storage that will not
      --  write among the stalled, and everything else on the clock.
      --  Sending all three to waiting made an operator unable to read
      --  any of them.
      Reason : constant Stabbypossum_Spool_Helpers.V2_Transition_Reason :=
        (case Stabbypossum_Spool_IO.V2.State (Job.Raw) is
           when Stabbypossum_Spool_Helpers.V2_Egress_State =>
             Stabbypossum_Spool_Helpers.V2_Delivery_Transient,
           when Stabbypossum_Spool_Helpers.V2_Local
              | Stabbypossum_Spool_Helpers.V2_Stalled =>
             Stabbypossum_Spool_Helpers.V2_Local_Storage_Unavailable,
           when others =>
             (if Remote
              then Stabbypossum_Spool_Helpers.V2_Remote_Work_Transient
              else Stabbypossum_Spool_Helpers.V2_Work_Transient));
      --  A delivery waits in its own lane's room; work that could not
      --  reach a machine waits in that machine's lane, named in the
      --  last error the outbound layer noted.
      Lane : constant Stabbypossum_Spool_Helpers.V2_Lane :=
        (if Reason = Stabbypossum_Spool_Helpers.V2_Remote_Work_Transient
         then Stabbypossum_Spool_Envelope.V2.Lane_Of_Destination
           (Stabbypossum_Spool_Envelope.V2.Host_Of_Last_Error (Last_Error))
         else Stabbypossum_Spool_Helpers.V2_Lane_Of
           (Stabbypossum_Spool_IO.V2.State (Job.Raw)));
      Target : constant Stabbypossum_Spool_Helpers.V2_Spool_State :=
        Stabbypossum_Spool_Helpers.V2_Next_State (Reason, Lane);
   begin
      if not Is_Ready (Queue) or else not Job.Valid
        or else Next_Retry_Count <=
          Stabbypossum_Spool_Envelope.V2.Retry_Count (Job.Decoded)
      then
         Status := Completion_Invalid;
         return;
      end if;
      Build_Retry_Control
        (Job, Target, Next_Due_Us,
         Next_Retry_Count, Status, Output_Status, Retry_Payload, Last_Error);
      if Status /= Completion_Succeeded then
         return;
      end if;
      Stabbypossum_Spool_IO.V2.Move_Claimed_With_Payload
        (Queue.Partition, Job.Raw, To_String (Retry_Payload),
         Target, Reason, Next_Due_Us, Result);
      Status := Map_Completion (Result);
      if Status = Completion_Succeeded then
         Job.Valid := False;
      elsif Status = Completion_Ambiguous then
         --  The control is in one folder, whichever it is, and that
         --  folder's thread reads it there; the queue goes on.
         Job.Valid := False;
      end if;
   end Defer;

   procedure Move_Terminal
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Target : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Reason : Stabbypossum_Spool_Helpers.V2_Transition_Reason;
      Now_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Status : out Completion_Status;
      Last_Error : String := "")
   is
      Payload : Unbounded_String;
      Encoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      Result : Stabbypossum_Spool_IO.V2.Transition_Status;
      Before : constant Claimed_Job := Job;
      --  The terminal states are one directory now, so why the control
      --  stopped comes from the transition reason and is kept in the
      --  envelope's last_result.
      Last_Result : constant Stabbypossum_Sanitization_Helpers.Last_Result :=
        (case Reason is
            when Stabbypossum_Spool_Helpers.V2_Work_Permanent =>
              Stabbypossum_Sanitization_Helpers.Business_Permanent,
            when Stabbypossum_Spool_Helpers.V2_Work_Exhausted =>
              Stabbypossum_Sanitization_Helpers.Business_Exhausted,
            when Stabbypossum_Spool_Helpers.V2_Work_Invalid =>
              Stabbypossum_Sanitization_Helpers.Business_Invalid,
            when others =>
              Stabbypossum_Sanitization_Helpers.Result_None);
   begin
      if not Is_Ready (Queue) or else not Job.Valid then
         Status := Completion_Invalid;
         return;
      end if;

      --  A retained terminal control must explain its terminal business
      --  result.  Persist that bounded classification while the item is
      --  still active, then move the same self-describing envelope.
      Stabbypossum_Spool_Envelope.V2.Encode_Canonical
        (State                 => Target,
         Queue_ID              => Queue_ID (Job),
         Logical_ID            =>
           Stabbypossum_Spool_Envelope.V2.Logical_ID (Job.Decoded),
         Scope                 =>
           Stabbypossum_Spool_Envelope.V2.Scope (Job.Decoded),
         Kind                  => Stabbypossum_Spool_Envelope.V2.Kind (Job.Decoded),
         UID                   => Stabbypossum_Spool_Envelope.V2.UID (Job.Decoded),
         Source                =>
           Stabbypossum_Spool_Envelope.V2.Source (Job.Decoded),
         Verified_Key_ID       =>
           Stabbypossum_Spool_Envelope.V2.Verified_Key_ID (Job.Decoded),
         Created_Us            =>
           Stabbypossum_Spool_Envelope.V2.Created_Us (Job.Decoded),
         Due_Us                =>
           Stabbypossum_Spool_Envelope.V2.Due_Us (Job.Decoded),
         Retry_Count           =>
           Stabbypossum_Spool_Envelope.V2.Retry_Count (Job.Decoded),
         Sanitization_Attempts =>
           Stabbypossum_Spool_Envelope.V2.Sanitization_Attempts (Job.Decoded),
         Last_Result           => Last_Result,
         Data                  => Stabbypossum_Spool_Envelope.V2.Data (Job.Decoded),
         Payload               => Payload,
         Status                => Encoded,
         --  A control that waited on a remote keeps the reason it waited
         --  for unless the stop brings a newer one.
         Last_Error            =>
           (if Last_Error /= "" then Last_Error
            else Stabbypossum_Spool_Envelope.V2.Last_Error (Job.Decoded)));
      if Encoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK then
         Status := Completion_Invalid;
         return;
      end if;
      Stabbypossum_Spool_IO.V2.Move_Claimed_With_Payload
        (Queue.Partition, Job.Raw, To_String (Payload),
         Target, Reason, Now_Us, Result);
      Status := Map_Completion (Result);
      if Status = Completion_Succeeded then
         Forget_Logical (Queue, Before);
         Job.Valid := False;
      elsif Status = Completion_Ambiguous then
         --  The control is in one folder, whichever it is, and that
         --  folder's thread reads it there; the queue goes on.
         Job.Valid := False;
      end if;
   end Move_Terminal;

   procedure Fail
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Now_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Status : out Completion_Status) is
   begin
      Move_Terminal
        (Queue, Job, Stabbypossum_Spool_Helpers.V2_Terminal,
         Stabbypossum_Spool_Helpers.V2_Work_Permanent, Now_Us, Status);
   end Fail;

   procedure Exhaust
     (Queue      : in out Queue_Handle;
      Job        : in out Claimed_Job;
      Now_Us     : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Status     : out Completion_Status;
      Last_Error : String := "") is
   begin
      Move_Terminal
        (Queue, Job, Stabbypossum_Spool_Helpers.V2_Terminal,
         Stabbypossum_Spool_Helpers.V2_Work_Exhausted, Now_Us, Status,
         Last_Error);
   end Exhaust;

   procedure Quarantine
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Now_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Status : out Completion_Status) is
   begin
      Move_Terminal
        (Queue, Job, Stabbypossum_Spool_Helpers.V2_Terminal,
         Stabbypossum_Spool_Helpers.V2_Work_Invalid, Now_Us, Status);
   end Quarantine;
   procedure Hold_Local
     (Queue  : in out Queue_Handle;
      Job    : in out Claimed_Job;
      Due_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Status : out Completion_Status)
   is
      Result : Stabbypossum_Spool_IO.V2.Transition_Status;
   begin
      if not Is_Ready (Queue) or else not Job.Valid then
         Status := Completion_Invalid;
         return;
      end if;
      Stabbypossum_Spool_IO.V2.Move_Claimed
        (Queue.Partition, Job.Raw, Stabbypossum_Spool_Helpers.V2_Stalled,
         Stabbypossum_Spool_Helpers.V2_Local_Storage_Unavailable, Due_Us,
         Result);
      Status := Map_Completion (Result);
      if Status = Completion_Succeeded then
         Job.Valid := False;
      end if;
   end Hold_Local;

end Stabbypossum_Durable_Spool.V2;
