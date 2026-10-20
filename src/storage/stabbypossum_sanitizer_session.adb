with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_FS;
with Stabbypossum_FS_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Account_Tarpit;
with Stabbypossum_Instance_Auto_Block;
with Stabbypossum_Instance_Reputation;
with Stabbypossum_Tarpit_Policy;
with Stabbypossum_Webfinger_Alias_Helpers;
with Stabbypossum_Storage;

package body Stabbypossum_Sanitizer_Session is
   package IO renames Stabbypossum_Spool_IO.V2;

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

      procedure Visit
        (Partition : in out IO.Partition_Handle;
         Outcome   : out Visit_Result) is
      begin
         Outcome := Visit_Idle;
         IO.Claim (Partition, Folder, Now_Us, Claim, Job);
         if Claim = IO.Control_Claimed then
            declare
               use type Stabbypossum_Spool_Helpers.V2_Spool_State;
               use type Stabbypossum_Spool_Envelope.V2.Envelope_Status;
               use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
               --  deferred holds two kinds of waiting: deliveries,
               --  which go back out by egress, and work that could
               --  not reach another machine, which goes back to
               --  ready to be done again.  The kind is in the
               --  envelope; one that does not decode keeps the old
               --  road, and egress quarantines it.
               Work : Boolean := False;
            begin
               if Folder = Stabbypossum_Spool_Helpers.V2_Deferred then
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
                   else Target),
                  (if Work
                   then Stabbypossum_Spool_Helpers.V2_Deferred_Work_Due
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
   exception
      when others =>
         Status := Sanitizer_Partition_Invalid;
   end Promote_One;

   procedure Route_One
     (State  : in out Session;
      Config : Stabbypossum_Server_Config.Server_Config;
      Now_Us : IO.V2_Timestamp;
      Status : out Cycle_Status)
   is
      --  How long this sender's instance is held back, in seconds.
      --  Zero means not held.
      --
      --  The tarpit is a delay and not a refusal, which is the whole
      --  point of it: the payload still arrives, late, so whoever votes
      --  keeps seeing what they are voting on.  A block would cut that
      --  and leave the standing frozen at whatever it was.
      --
      --    opaque instance     what the policy says, flat
      --    bad reputation      what the Bayesian says
      --
      --  Both come from Stabbypossum_Tarpit_Policy.  The forty-eight hours
      --  were written out here as a literal once, next to the constant
      --  in the policy that already said it.
      function Tarpit_Delay (Key_ID : String) return Natural is
         Base : constant String :=
           Ada.Strings.Unbounded.To_String (Config.Basedir);
         Host : constant String :=
           Stabbypossum_Webfinger_Alias_Helpers.Host (Key_ID);
         --  The account's own hold, if it left a follow of ours
         --  unanswered; it does not depend on what is known of its host.
         Account_Hold : constant Natural :=
           Stabbypossum_Account_Tarpit.Remaining_Seconds (Base, Key_ID);
      begin
         if Host = "" then
            return Account_Hold;
         end if;
         declare
            Opaque : constant Boolean :=
              Stabbypossum_Instance_Auto_Block.Is_Opaque (Base, Host);
            Standing : constant Stabbypossum_Tarpit_Policy.Sender_Standing :=
              Stabbypossum_Instance_Reputation.Standing
                (Base, Host,
                 Stabbypossum_Storage.Local_User_Count (Config),
                 Opaque => Opaque);
         begin
            --  One question, asked once: the policy weighs the opacity
            --  and the votes together and answers with the delay.
            --  The longer of the instance's delay and the account's own
            --  hold, if it left a follow of ours unanswered.
            return Natural'Max
              (Stabbypossum_Tarpit_Policy.Next_Delay_Seconds
                 (Standing => Standing, Held_For_Seconds => 0),
               Account_Hold);
         end;
      exception
         when others =>
            return 0;
      end Tarpit_Delay;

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
                        Hold : constant Natural :=
                          (if From_Peer
                           then Tarpit_Delay
                                  (Stabbypossum_Spool_Envelope.V2
                                     .Verified_Key_ID (Envelope))
                           else 0);
                     begin
                        if Hold > 0 then
                           --  Held back: the delay is the payload's
                           --  new hour, and tarpit releases it when
                           --  that hour comes.
                           Reason :=
                             Stabbypossum_Spool_Helpers.V2_Route_Tarpit;
                           Due := Now_Us
                             + IO.V2_Timestamp (Hold) * 1_000_000;
                        elsif From_Peer then
                           --  From another instance: still raw, so
                           --  it is cleaned before it is judged.
                           --
                           --  Routing by destination count belongs
                           --  here too -- a payload that still has
                           --  several is not a payload yet -- but
                           --  only once ingress can expand one.
                           --  Today it can only clean, so sending a
                           --  canonical parent there leaves it
                           --  sitting in a folder whose thread has
                           --  nothing to do with it.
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
