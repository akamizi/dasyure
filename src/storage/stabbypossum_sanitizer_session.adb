with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_FS;
with Stabbypossum_JSON;
with Stabbypossum_FS_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Gate;

package body Stabbypossum_Sanitizer_Session is
   package IO renames Stabbypossum_Spool_IO.V2;

   --  How long a memory state's worker waits on its queue before it looks
   --  round once (its gauge, its handler) and waits again.
   Memory_Wait : constant Duration := 60.0;

   use type IO.Claim_Status;
   use type IO.Open_Status;
   use type Stabbypossum_FS_Helpers.Filesystem_Entry_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;

   procedure Open
     (State      : in out Session;
      Base       : String;
      Generation : String) is
   begin
      State.Base := To_Unbounded_String (Base);
      State.Generation := To_Unbounded_String (Generation);
      State.Last := Null_Unbounded_String;
   end Open;

   function Next_Due (State : Session) return IO.V2_Timestamp is
     (State.Next_Due);

   --  The earlier of two hours, 0 being none.
   procedure Note_Due (Earliest : in out IO.V2_Timestamp; Due : IO.V2_Timestamp)
   is
   begin
      if Due /= 0 and then (Earliest = 0 or else Due < Earliest) then
         Earliest := Due;
      end if;
   end Note_Due;

   package Name_Sets is new Ada.Containers.Indefinite_Ordered_Sets
     (Element_Type => String);

   type Visit_Result is (Visit_Idle, Visit_Processed, Visit_Failed);

   --  One pass of one folder's thread over every partition on the disk,
   --  starting after the one the last pass worked: Visit is asked of each
   --  in turn until one has done something.
   generic
      with procedure Visit
        (Partition : in out IO.Partition_Handle;
         Result    : out Visit_Result);
   procedure Round (State : in out Session; Status : out Cycle_Status);

   procedure Round (State : in out Session; Status : out Cycle_Status) is
      Base : constant String := To_String (State.Base);
      Root : constant String := Ada.Directories.Compose (Base, "spool");
      Last : constant String := To_String (State.Last);
      Names : Name_Sets.Set;
      Done : Boolean := False;

      procedure Add
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         pragma Unreferenced (Path);
      begin
         if Kind = Stabbypossum_FS_Helpers.Entry_Directory
           and then Stabbypossum_Spool_Helpers.Valid_V2_Partition (Name)
         then
            Names.Include (Name);
         end if;
      end Add;

      procedure Try (Name : String) is
         Handle : IO.Partition_Handle;
         Opened : IO.Open_Status;
         Result : Visit_Result;
      begin
         IO.Attach_Partition
           (Base, Name, To_String (State.Generation), Handle, Opened);
         if Opened /= IO.Partition_Opened then
            return;
         end if;
         Visit (Handle, Result);
         if Result /= Visit_Idle then
            State.Last := To_Unbounded_String (Name);
            Status := (if Result = Visit_Processed then Sanitizer_Processed
                       else Sanitizer_Partition_Invalid);
            Done := True;
         end if;
      end Try;
   begin
      Status := Sanitizer_Idle;
      if not Ada.Directories.Exists (Root) then
         return;
      end if;
      if not Stabbypossum_FS.Scan_Immediate_Entries_Under (Root, Add'Access) then
         Stabbypossum_Log.Error_XULF
           (Context => "spool-v2.sanitizer-session",
            Event   => "spool-list-failed",
            Reason  => "spool-root-not-fully-listed",
            File    => "src/storage/stabbypossum_sanitizer_session.adb",
            Line    => 1,
            Site    => "xulf-64709876-283f-4b44-bb26-0880e051f41f",
            Extra   => Stabbypossum_Log.Field ("path", Root)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "path,retry");
      end if;
      for Name of Names loop
         if Name > Last then
            Try (Name);
            exit when Done;
         end if;
      end loop;
      if not Done then
         for Name of Names loop
            if Name <= Last then
               Try (Name);
               exit when Done;
            end if;
         end loop;
      end if;
   end Round;

   procedure Process_One
     (State  : in out Session;
      Now_Us : IO.V2_Timestamp;
      Status : out Cycle_Status;
      Result : out Stabbypossum_Spool_Sanitizer.Sanitizer_Result)
   is
      Claim : IO.Claim_Status;
      Job : IO.Physical_Job;

      procedure Visit
        (Partition : in out IO.Partition_Handle;
         Outcome   : out Visit_Result) is
      begin
         Outcome := Visit_Idle;
         IO.Claim
           (Partition,
            Stabbypossum_Spool_Helpers.V2_Ingress, 0,
            Claim, Job);
         if Claim = IO.Control_Claimed then
            begin
               Stabbypossum_Spool_Sanitizer.Sanitize
                 (Partition, Job, Now_Us, Result);
            exception
               when Error : others =>
                  --  The control was never moved, so handing the
                  --  claim back just means doing it again.
                  IO.Abandon (Partition, Job);
                  Stabbypossum_Log.Error_XULF
                    (Context => "spool-v2.sanitizer-session",
                     Event   => "claim-abandoned",
                     Reason  => "exception",
                     File    =>
                       "src/storage/stabbypossum_sanitizer_session.adb",
                     Line    => 184,
                     Site    => "xulf-0c5fec99-4330-48b1-b1c3-ddfa2de4b116",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "sanitize-one")
                       & Stabbypossum_Log.Field
                         ("queue-id", IO.Queue_ID (Job))
                       & Stabbypossum_Log.Field
                         ("exception",
                          Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields =>
                       "action,queue-id,exception,retry");
                  raise;
            end;
            --  Every path out of a stage ends in the rename or in
            --  Abandon.  A stage that returns still holding its
            --  claim leaves the payload invisible to every other
            --  stage for the life of the process -- no error, no
            --  log, no way back.  This is the backstop.
            if IO.Is_Claimed (Job) then
               IO.Abandon (Partition, Job);
            end if;
            Outcome := Visit_Processed;
         elsif Claim = IO.Claim_IO_Failure then
            Outcome := Visit_Failed;
         end if;
      end Visit;

      procedure Pass is new Round (Visit);
   begin
      Result := Stabbypossum_Spool_Sanitizer.No_Sanitization_Job;
      if IO.Memory_Active then
         declare
            Partition : IO.Partition_Handle;
            Got : Boolean;
         begin
            IO.Take (Stabbypossum_Spool_Helpers.V2_Ingress, Memory_Wait,
                     Partition, Job, Got);
            Status := Sanitizer_Idle;
            if Got then
               begin
                  Stabbypossum_Spool_Sanitizer.Sanitize
                    (Partition, Job, Now_Us, Result);
               exception
                  when others =>
                     IO.Abandon (Partition, Job);
                     raise;
               end;
               --  Not moved: back into its queue, and the worker pauses
               --  before taking again rather than spin on it.
               if IO.Is_Claimed (Job) then
                  IO.Abandon (Partition, Job);
                  Status := Sanitizer_Partition_Invalid;
               else
                  Status := Sanitizer_Processed;
               end if;
            end if;
         end;
         return;
      end if;
      Pass (State, Status);
   exception
      when others =>
         Status := Sanitizer_Partition_Invalid;
         Result := Stabbypossum_Spool_Sanitizer.Sanitizer_IO_Failure;
   end Process_One;

   procedure Validate_One
     (State  : in out Session;
      Config : Stabbypossum_Server_Config.Server_Config;
      Now_Us : IO.V2_Timestamp;
      Status : out Cycle_Status;
      Result : out Stabbypossum_Spool_Validator.Validator_Result)
   is
      Claim : IO.Claim_Status;
      Job : IO.Physical_Job;

      procedure Visit
        (Partition : in out IO.Partition_Handle;
         Outcome   : out Visit_Result) is
      begin
         Outcome := Visit_Idle;
         IO.Claim
           (Partition,
            Stabbypossum_Spool_Helpers.V2_Validation, 0,
            Claim, Job);
         if Claim = IO.Control_Claimed then
            begin
               Stabbypossum_Spool_Validator.Validate
                 (Config, Partition, Job, Now_Us, Result);
            exception
               when Error : others =>
                  --  The control was never moved, so handing the
                  --  claim back just means doing it again.
                  IO.Abandon (Partition, Job);
                  Stabbypossum_Log.Error_XULF
                    (Context => "spool-v2.sanitizer-session",
                     Event   => "claim-abandoned",
                     Reason  => "exception",
                     File    =>
                       "src/storage/stabbypossum_sanitizer_session.adb",
                     Line    => 259,
                     Site    => "xulf-ca683a7e-612d-4117-9866-70df72f0dbc3",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "validate-one")
                       & Stabbypossum_Log.Field
                         ("queue-id", IO.Queue_ID (Job))
                       & Stabbypossum_Log.Field
                         ("exception",
                          Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields =>
                       "action,queue-id,exception,retry");
                  raise;
            end;
            --  Every path out of a stage ends in the rename or in
            --  Abandon.  A stage that returns still holding its
            --  claim leaves the payload invisible to every other
            --  stage for the life of the process -- no error, no
            --  log, no way back.  This is the backstop.
            if IO.Is_Claimed (Job) then
               IO.Abandon (Partition, Job);
            end if;
            Outcome := Visit_Processed;
         elsif Claim = IO.Claim_IO_Failure then
            Outcome := Visit_Failed;
         end if;
      end Visit;

      procedure Pass is new Round (Visit);
   begin
      Result := Stabbypossum_Spool_Validator.No_Validation_Job;
      if IO.Memory_Active then
         declare
            Partition : IO.Partition_Handle;
            Got : Boolean;
         begin
            IO.Take (Stabbypossum_Spool_Helpers.V2_Validation, Memory_Wait,
                     Partition, Job, Got);
            Status := Sanitizer_Idle;
            if Got then
               begin
                  Stabbypossum_Spool_Validator.Validate
                    (Config, Partition, Job, Now_Us, Result);
               exception
                  when others =>
                     IO.Abandon (Partition, Job);
                     raise;
               end;
               if IO.Is_Claimed (Job) then
                  IO.Abandon (Partition, Job);
                  Status := Sanitizer_Partition_Invalid;
               else
                  Status := Sanitizer_Processed;
               end if;
            end if;
         end;
         return;
      end if;
      Pass (State, Status);
   exception
      when others =>
         Status := Sanitizer_Partition_Invalid;
         Result := Stabbypossum_Spool_Validator.Validator_IO_Failure;
   end Validate_One;

   procedure Promote_One
     (State  : in out Session;
      Folder : IO.V2_Stage;
      Target : IO.V2_State;
      Reason : IO.V2_Reason;
      Now_Us : IO.V2_Timestamp;
      Status : out Cycle_Status)
   is
      Claim : IO.Claim_Status;
      Move  : IO.Transition_Status;
      use type IO.Transition_Status;
      Job   : IO.Physical_Job;
      Earliest : IO.V2_Timestamp := 0;

      procedure Visit
        (Partition : in out IO.Partition_Handle;
         Outcome   : out Visit_Result)
      is
         Due : IO.V2_Timestamp;
      begin
         Outcome := Visit_Idle;
         IO.Claim (Partition, Folder, Now_Us, Claim, Job, Due);
         Note_Due (Earliest, Due);
         if Claim = IO.Control_Claimed then
            declare
               use type Stabbypossum_Spool_Helpers.V2_Spool_State;
               use type Stabbypossum_Spool_Envelope.V2.Envelope_Status;
               use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
               --  deferred-k holds two kinds of waiting: deliveries,
               --  which go back out by egress-k, and work that could
               --  not reach another machine, which goes back to
               --  ready to be done again.  The kind is in the
               --  envelope; one that does not decode keeps the old
               --  road, and egress quarantines it.
               Work : Boolean := False;
               --  tarpit holds two kinds too: a payload held after
               --  validation, clean, which goes back there to be asked
               --  again, and one an older release held raw at tmp,
               --  which still has to be cleaned.
               Clean : Boolean := False;
            begin
               if Folder = Stabbypossum_Spool_Helpers.V2_Tarpit then
                  declare
                     use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Form;
                     Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
                     Decoded  : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
                  begin
                     Stabbypossum_Spool_Envelope.V2.Decode
                       (IO.Payload (Job), Folder, IO.Queue_ID (Job),
                        Envelope, Decoded);
                     Clean :=
                       Decoded = Stabbypossum_Spool_Envelope.V2.Envelope_OK
                       and then Stabbypossum_Spool_Envelope.V2.Form (Envelope)
                         = Stabbypossum_Spool_Envelope_Helpers.Canonical_Form;
                  end;
               end if;
               if Folder in Stabbypossum_Spool_Helpers.V2_Deferred_State then
                  declare
                     Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
                     Decoded  : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
                  begin
                     Stabbypossum_Spool_Envelope.V2.Decode
                       (IO.Payload (Job), Folder, IO.Queue_ID (Job),
                        Envelope, Decoded);
                     Work :=
                       Decoded = Stabbypossum_Spool_Envelope.V2.Envelope_OK
                       and then Stabbypossum_Spool_Envelope.V2.Kind (Envelope)
                         /= Stabbypossum_Spool_Envelope_Helpers.Output_Job;
                  end;
               end if;
               --  Due_Us 0: the hour that put it here has passed and
               --  the folder it goes to is not a timed one.
               IO.Move_Claimed
                 (Partition, Job,
                  (if Work then Stabbypossum_Spool_Helpers.V2_Ready
                   elsif Clean then Stabbypossum_Spool_Helpers.V2_Validation
                   else Target),
                  (if Work
                   then Stabbypossum_Spool_Helpers.V2_Deferred_Work_Due
                   elsif Clean
                   then Stabbypossum_Spool_Helpers.V2_Tarpit_Revalidate
                   else Reason),
                  0, Move);
               if Move /= IO.Transition_Succeeded then
                  IO.Abandon (Partition, Job);
                  Stabbypossum_Log.Error_XULF
                    (Context => "spool-v2.promotion",
                     Event   => "move-failed",
                     Reason  => IO.Transition_Status'Image (Move),
                     File    =>
                       "src/storage/stabbypossum_sanitizer_session.adb",
                     Line    => 1,
                     Site    => "xulf-5b1c7e04-9a83-4d26-bf70-2c48e1d6a903",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("action",
                          Stabbypossum_Spool_Helpers.V2_State_Directory_Name
                            (Folder))
                       & Stabbypossum_Log.Field
                         ("target",
                          Stabbypossum_Spool_Helpers.V2_State_Directory_Name
                            (Target))
                       & Stabbypossum_Log.Field
                         ("queue-id", IO.Queue_ID (Job))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields =>
                       "action,target,queue-id,retry");
               end if;
            exception
               when Error : others =>
                  --  Nothing was moved, so handing the claim back
                  --  means the payload is promoted next pass.
                  IO.Abandon (Partition, Job);
                  Stabbypossum_Log.Error_XULF
                    (Context => "spool-v2.promotion",
                     Event   => "claim-abandoned",
                     Reason  => "exception",
                     File    =>
                       "src/storage/stabbypossum_sanitizer_session.adb",
                     Line    => 1,
                     Site    => "xulf-cf20b845-6e91-4a37-83d5-70b1e94c2a68",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("action",
                          Stabbypossum_Spool_Helpers.V2_State_Directory_Name
                            (Folder))
                       & Stabbypossum_Log.Field
                         ("queue-id", IO.Queue_ID (Job))
                       & Stabbypossum_Log.Field
                         ("exception",
                          Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields =>
                       "action,queue-id,exception,retry");
            end;
            --  Every path out of a stage ends in the rename or in
            --  Abandon.  A stage that returns still holding its
            --  claim leaves the payload invisible to every other
            --  stage for the life of the process -- no error, no
            --  log, no way back.  This is the backstop.
            if IO.Is_Claimed (Job) then
               IO.Abandon (Partition, Job);
            end if;
            Outcome := Visit_Processed;
         elsif Claim = IO.Claim_IO_Failure then
            Outcome := Visit_Failed;
         end if;
      end Visit;

      procedure Pass is new Round (Visit);
   begin
      Pass (State, Status);
      State.Next_Due := Earliest;
   exception
      when others =>
         State.Next_Due := 0;
         Status := Sanitizer_Partition_Invalid;
   end Promote_One;

   procedure Rate_One
     (State  : in out Session;
      Config : Stabbypossum_Server_Config.Server_Config;
      Now_Us : IO.V2_Timestamp;
      Status : out Cycle_Status)
   is
      use type IO.Transition_Status;
      use type Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      use type Stabbypossum_Remote_Policy.Gate_Action;
      Claim : IO.Claim_Status;
      Move  : IO.Transition_Status;
      Job   : IO.Physical_Job;
      Earliest : IO.V2_Timestamp := 0;

      procedure Visit
        (Partition : in out IO.Partition_Handle;
         Outcome   : out Visit_Result)
      is
         Due : IO.V2_Timestamp;
      begin
         Outcome := Visit_Idle;
         IO.Claim
           (Partition, Stabbypossum_Spool_Helpers.V2_Rate, Now_Us,
            Claim, Job, Due);
         Note_Due (Earliest, Due);
         if Claim = IO.Control_Claimed then
            begin
               declare
                  Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
                  Decoded  : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
                  Reason   : Stabbypossum_Spool_Helpers.V2_Transition_Reason;
                  Due      : IO.V2_Timestamp := 0;
               begin
                  Stabbypossum_Spool_Envelope.V2.Decode
                    (IO.Payload (Job), Stabbypossum_Spool_Helpers.V2_Rate,
                     IO.Queue_ID (Job), Envelope, Decoded);
                  if Decoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK
                  then
                     Reason := Stabbypossum_Spool_Helpers.V2_Invalid;
                  else
                     declare
                        Verdict : constant
                          Stabbypossum_Remote_Policy_Gate.Verdict :=
                            Stabbypossum_Remote_Policy_Gate.At_Rate
                              (Config     => Config,
                               Kind       =>
                                 Stabbypossum_Spool_Envelope.V2.Kind
                                   (Envelope),
                               Source     =>
                                 Stabbypossum_Spool_Envelope.V2.Source
                                   (Envelope),
                               UID        =>
                                 Stabbypossum_Spool_Envelope.V2.UID
                                   (Envelope),
                               Key_ID     =>
                                 Stabbypossum_Spool_Envelope.V2
                                   .Verified_Key_ID (Envelope),
                               Data       =>
                                 Stabbypossum_Spool_Envelope.V2.Data
                                   (Envelope),
                               Created_Us => Long_Long_Integer
                                 (Stabbypossum_Spool_Envelope.V2.Created_Us
                                    (Envelope)),
                               Now_Us     => Long_Long_Integer (Now_Us));
                     begin
                        case Verdict.Action is
                           when Stabbypossum_Remote_Policy.Pass
                              | Stabbypossum_Remote_Policy.Queue_For_Rate =>
                              Reason :=
                                Stabbypossum_Spool_Helpers.V2_Rate_Released;
                              --  Counted, its latency not over yet: it
                              --  waits that out in tarpit, marked, so
                              --  validation lets it pass then without
                              --  counting it a second time.
                              if Verdict.Until_Us > Long_Long_Integer (Now_Us) then
                                 declare
                                    Data    : Stabbypossum_JSON.Value :=
                                      Stabbypossum_Spool_Envelope.V2.Data (Envelope);
                                    Payload : Unbounded_String;
                                    Encoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
                                    Marked  : IO.Transition_Status;
                                 begin
                                    Stabbypossum_Remote_Policy_Gate.Mark_Counted (Data);
                                    Stabbypossum_Spool_Envelope.V2.Encode_Canonical
                                      (State                 => Stabbypossum_Spool_Helpers.V2_Tarpit,
                                       Queue_ID              => IO.Queue_ID (Job),
                                       Logical_ID            => Stabbypossum_Spool_Envelope.V2.Logical_ID (Envelope),
                                       Scope                 => Stabbypossum_Spool_Envelope.V2.Scope (Envelope),
                                       Kind                  => Stabbypossum_Spool_Envelope.V2.Kind (Envelope),
                                       UID                   => Stabbypossum_Spool_Envelope.V2.UID (Envelope),
                                       Source                => Stabbypossum_Spool_Envelope.V2.Source (Envelope),
                                       Verified_Key_ID       => Stabbypossum_Spool_Envelope.V2.Verified_Key_ID (Envelope),
                                       Created_Us            => Stabbypossum_Spool_Envelope.V2.Created_Us (Envelope),
                                       Due_Us                => Stabbypossum_Spool_Envelope.V2.Due_Us (Envelope),
                                       Retry_Count           => Stabbypossum_Spool_Envelope.V2.Retry_Count (Envelope),
                                       Sanitization_Attempts => Stabbypossum_Spool_Envelope.V2.Sanitization_Attempts (Envelope),
                                       Last_Result           => Stabbypossum_Spool_Envelope.V2.Last_Result (Envelope),
                                       Data                  => Data,
                                       Payload               => Payload,
                                       Status                => Encoded);
                                    Marked := IO.Transition_Invalid;
                                    if Encoded = Stabbypossum_Spool_Envelope.V2.Envelope_OK then
                                       IO.Replace_Claimed
                                         (Partition, Job, To_String (Payload), Marked);
                                    end if;
                                    if Marked /= IO.Transition_Succeeded then
                                       --  It still waits its latency;
                                       --  unmarked, validation sends it
                                       --  to rate once more after.
                                       Stabbypossum_Log.Error_XULF
                                         (Context => "spool.rate",
                                          Event   => "mark-not-written",
                                          Reason  => IO.Transition_Status'Image (Marked),
                                          File    => "src/storage/stabbypossum_sanitizer_session.adb",
                                          Line    => 2,
                                          Site    => "xulf-4f8a2c63-1d97-4e5b-b0a3-6c2e9d7f1a58",
                                          Extra   =>
                                            Stabbypossum_Log.Field ("queue-id", IO.Queue_ID (Job))
                                            & Stabbypossum_Log.Field ("retry", "true"),
                                          Required_Fields => "queue-id,retry");
                                    end if;
                                 end;
                                 Reason := Stabbypossum_Spool_Helpers.V2_Rate_Counted;
                                 Due := IO.V2_Timestamp (Verdict.Until_Us);
                              end if;
                           when Stabbypossum_Remote_Policy.Hold =>
                              Reason :=
                                Stabbypossum_Spool_Helpers.V2_Rate_Wait;
                              Due := IO.V2_Timestamp (Verdict.Until_Us);
                           when Stabbypossum_Remote_Policy.Stop =>
                              Reason :=
                                Stabbypossum_Spool_Helpers.V2_Rate_Refused;
                              Stabbypossum_Log.Info_XULF
                                (Context => "spool.rate",
                                 Event   => "stopped",
                                 Reason  => "blocked-or-expired",
                                 File    =>
                                   "src/storage/stabbypossum_sanitizer_session.adb",
                                 Line    => 1,
                                 Site    =>
                                   "xulf-6a1f3e08-4c27-4b9d-a5e3-0d8b7c2f9e14",
                                 Extra   =>
                                   Stabbypossum_Log.Field
                                     ("queue-id", IO.Queue_ID (Job))
                                   & Stabbypossum_Log.Field
                                     ("key-id",
                                      Stabbypossum_Spool_Envelope.V2
                                        .Verified_Key_ID (Envelope))
                                   & Stabbypossum_Log.Field ("retry", "false"),
                                 Required_Fields => "queue-id,key-id,retry");
                        end case;
                     end;
                  end if;
                  IO.Move_Claimed
                    (Partition, Job,
                     Stabbypossum_Spool_Helpers.V2_Next_State (Reason),
                     Reason, Due, Move);
                  if Move /= IO.Transition_Succeeded then
                     IO.Abandon (Partition, Job);
                     Stabbypossum_Log.Error_XULF
                       (Context => "spool.rate",
                        Event   => "move-failed",
                        Reason  => IO.Transition_Status'Image (Move),
                        File    =>
                          "src/storage/stabbypossum_sanitizer_session.adb",
                        Line    => 1,
                        Site    => "xulf-3c9e7b25-1d64-4f80-b2a7-5e0f4d1c8a93",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("target",
                             Stabbypossum_Spool_Helpers
                               .V2_State_Directory_Name
                                 (Stabbypossum_Spool_Helpers.V2_Next_State
                                    (Reason)))
                          & Stabbypossum_Log.Field
                            ("queue-id", IO.Queue_ID (Job))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "target,queue-id,retry");
                  end if;
               end;
            exception
               when Error : others =>
                  IO.Abandon (Partition, Job);
                  Stabbypossum_Log.Error_XULF
                    (Context => "spool.rate",
                     Event   => "claim-abandoned",
                     Reason  => "exception",
                     File    =>
                       "src/storage/stabbypossum_sanitizer_session.adb",
                     Line    => 1,
                     Site    => "xulf-9d4b2a61-7e35-4c18-8f06-b1a3c5e7d240",
                     Extra   =>
                       Stabbypossum_Log.Field ("queue-id", IO.Queue_ID (Job))
                       & Stabbypossum_Log.Field
                         ("exception", Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields => "queue-id,exception,retry");
            end;
            if IO.Is_Claimed (Job) then
               IO.Abandon (Partition, Job);
            end if;
            Outcome := Visit_Processed;
         elsif Claim = IO.Claim_IO_Failure then
            Outcome := Visit_Failed;
         end if;
      end Visit;

      procedure Pass is new Round (Visit);
   begin
      Pass (State, Status);
      State.Next_Due := Earliest;
   exception
      when others =>
         State.Next_Due := 0;
         Status := Sanitizer_Partition_Invalid;
   end Rate_One;

   procedure Route_One
     (State  : in out Session;
      Config : Stabbypossum_Server_Config.Server_Config;
      Now_Us : IO.V2_Timestamp;
      Status : out Cycle_Status)
   is
      pragma Unreferenced (Config);
      use type IO.Transition_Status;
      use type Stabbypossum_Spool_Envelope.V2.Envelope_Status;
      use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      Claim : IO.Claim_Status;
      Move  : IO.Transition_Status;
      Job   : IO.Physical_Job;

      procedure Visit
        (Partition : in out IO.Partition_Handle;
         Outcome   : out Visit_Result) is
      begin
         Outcome := Visit_Idle;
         IO.Claim
           (Partition, Stabbypossum_Spool_Helpers.V2_Tmp, Now_Us,
            Claim, Job);
         if Claim = IO.Control_Claimed then
            begin
               declare
                  Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
                  Decoded  : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
                  Reason   : Stabbypossum_Spool_Helpers.V2_Transition_Reason;
                  Due      : IO.V2_Timestamp := 0;
               begin
                  Stabbypossum_Spool_Envelope.V2.Decode
                    (IO.Payload (Job), Stabbypossum_Spool_Helpers.V2_Tmp,
                     IO.Queue_ID (Job), Envelope, Decoded);

                  if Decoded /= Stabbypossum_Spool_Envelope.V2.Envelope_OK
                  then
                     --  Not a payload.  It stops; it is not deleted,
                     --  because "not valid" is a judgement and a
                     --  judgement must not be able to destroy one.
                     Reason := Stabbypossum_Spool_Helpers.V2_Invalid;
                  else
                     Due := Stabbypossum_Spool_Envelope.V2.Due_Us (Envelope);
                     declare
                        From_Peer : constant Boolean :=
                          Stabbypossum_Spool_Envelope.V2.Source (Envelope)
                            = Stabbypossum_Spool_Envelope_Helpers
                                .ActivityPub_HTTP_Source;
                     begin
                        --  A peer that is held back waits after
                        --  validation now, where its payload is clean
                        --  and its reader is known.
                        if From_Peer then
                           --  From another instance: still raw, so
                           --  it is cleaned before it is judged.
                           Reason := Stabbypossum_Spool_Helpers
                                       .V2_Publish_Untrusted;
                        else
                           Reason := Stabbypossum_Spool_Helpers
                                       .V2_Publish_Trusted_Ready;
                        end if;
                     end;
                  end if;

                  IO.Move_Claimed
                    (Partition, Job,
                     Stabbypossum_Spool_Helpers.V2_Next_State (Reason),
                     Reason, Due, Move);
                  if Move /= IO.Transition_Succeeded then
                     IO.Abandon (Partition, Job);
                     Stabbypossum_Log.Error_XULF
                       (Context => "spool.tmp",
                        Event   => "move-failed",
                        Reason  => IO.Transition_Status'Image (Move),
                        File    =>
                          "src/storage/stabbypossum_sanitizer_session.adb",
                        Line    => 1,
                        Site    => "xulf-1e6c93b7-0a54-4d28-9f31-6b7025cae841",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "route-tmp")
                          & Stabbypossum_Log.Field
                            ("target",
                             Stabbypossum_Spool_Helpers
                               .V2_State_Directory_Name
                                 (Stabbypossum_Spool_Helpers.V2_Next_State
                                    (Reason)))
                          & Stabbypossum_Log.Field
                            ("queue-id", IO.Queue_ID (Job))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields =>
                          "action,target,queue-id,retry");
                  end if;
               end;
            exception
               when Error : others =>
                  IO.Abandon (Partition, Job);
                  Stabbypossum_Log.Error_XULF
                    (Context => "spool.tmp",
                     Event   => "claim-abandoned",
                     Reason  => "exception",
                     File    =>
                       "src/storage/stabbypossum_sanitizer_session.adb",
                     Line    => 1,
                     Site    => "xulf-73a1f5d0-28be-4c96-b04a-1f5e83d92c67",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "route-tmp")
                       & Stabbypossum_Log.Field
                         ("queue-id", IO.Queue_ID (Job))
                       & Stabbypossum_Log.Field
                         ("exception",
                          Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields =>
                       "action,queue-id,exception,retry");
            end;
            --  Every path out of a stage ends in the rename or in
            --  Abandon.  A stage that returns still holding its
            --  claim leaves the payload invisible to every other
            --  stage for the life of the process -- no error, no
            --  log, no way back.  This is the backstop.
            if IO.Is_Claimed (Job) then
               IO.Abandon (Partition, Job);
            end if;
            Outcome := Visit_Processed;
         elsif Claim = IO.Claim_IO_Failure then
            Outcome := Visit_Failed;
         end if;
      end Visit;

      procedure Pass is new Round (Visit);
   begin
      Pass (State, Status);
   exception
      when others =>
         Status := Sanitizer_Partition_Invalid;
   end Route_One;

end Stabbypossum_Sanitizer_Session;
