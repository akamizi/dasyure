--  tmp and the eight lanes in memory (doc/spool-memory.md, "Egress and
--  tmp in memory"), with the real journal writer:
--
--  S: in the server, a publication before the spool has started is
--     refused ("spool starting"), nothing written.
--  L: a full lane blocks nothing: a dispatch into a lane at its cap goes
--     to the lane's room, due now, by V2_Lane_Full, its retry count
--     untouched, and ready goes on; the room passes over the lane's
--     outputs while it is full, and takes them in once it has room.
--  T: a delivery sent ends with an end line: nothing at the door, no file
--     in sent/, gone after a start; one deferred goes to its room through
--     a staging file and comes back to the door.
--  P: an HTTP publication whose line is not durable within its budget is
--     handed to tmp's worker and answered try again; a second one of the
--     same identity meanwhile is answered try again too; the worker
--     settles it once the line is durable, and the identity is then
--     already present.
--  W: at most four HTTP tasks wait on the journal; the fifth is turned
--     away at once.
--  R: a journal with more live messages in a state than its places is
--     queued whole, the state over its limit refusing new places; one
--     with more than the state's ring fails the start, before anything is
--     queued.
--  I: C2S identities: a repeat is in flight, then answered with what the
--     first made; the sweep removes an expired one from its expiry entry,
--     and never renames a marker taken again since.
--
--  Runs against an empty directory given as the only argument.

with Ada.Command_Line;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Interfaces;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_C2S_Idempotency;
with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Fault_Hang;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_IO.V2;
with Stabbypossum_Spool_Journal;
with Stabbypossum_Spool_Queues;
with Stabbypossum_Spool_Validator;

procedure Stabbypossum_Spool_Lanes_Memory_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;
   package IO renames Stabbypossum_Spool_IO.V2;
   package Q renames Stabbypossum_Spool_Helpers;
   package J renames Stabbypossum_Spool_Journal;
   package MQ renames Stabbypossum_Spool_Queues;
   package Idem renames Stabbypossum_C2S_Idempotency;

   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Durable.Publication_Status;
   use type Stabbypossum_Sanitizer_Session.Cycle_Status;
   use type Idem.Decision;

   package Name_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1) else "");
   Generation : constant String := "1788361234567800-000";
   Now_Us : constant Q.V2_Timestamp := Durable.Current_Unix_Microseconds;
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

   Partition_Root : constant String :=
     Ada.Directories.Compose (Ada.Directories.Compose (Base, "spool"), "p-g");

   procedure Find_All (Dir : String; Found : in out Name_Sets.Set) is
      use Ada.Directories;
      Search : Search_Type;
      Item   : Directory_Entry_Type;
   begin
      if not Exists (Dir) then
         return;
      end if;
      Start_Search (Search, Dir, "");
      while More_Entries (Search) loop
         Get_Next_Entry (Search, Item);
         if Kind (Item) = Directory
           and then Simple_Name (Item) not in "." | ".."
         then
            Find_All (Full_Name (Item), Found);
         elsif Kind (Item) = Ordinary_File then
            Found.Include (Full_Name (Item));
         end if;
      end loop;
      End_Search (Search);
   end Find_All;

   function Files (Folder : String) return Natural is
      Found : Name_Sets.Set;
   begin
      Find_All (Ada.Directories.Compose (Partition_Root, Folder), Found);
      return Natural (Found.Length);
   end Files;

   Host : constant String := "lane-full.example";
   Lane : constant Q.V2_Lane := Q.V2_Lane_Of_Host (Host);
   Door : constant Q.V2_Spool_State := Q.V2_Egress_Of (Lane);
   Room : constant Q.V2_Spool_State := Q.V2_Deferred_Of (Lane);
   Door_Queue : constant MQ.Memory_State :=
     MQ.Memory_State'Val (MQ.Memory_State'Pos (MQ.Egress_0) + Natural (Lane));

   Queue : Durable.Queue_Handle;
   Opened : Durable.Open_Status;
   Published : Durable.Publication_Status;
   Config : Stabbypossum_Server_Config.Server_Config;
   Session : Stabbypossum_Sanitizer_Session.Session;
   Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
   Validated : Stabbypossum_Spool_Validator.Validator_Result;

   procedure Publish
     (Tag : String; ID : out Unbounded_String; Logical : String := "")
   is
      Data : Value := Create_Object;
      Message : Value := Create_Object;
   begin
      Set_Field (Message, "type", "Create");
      Set_Field (Message, "id", "https://here.example/" & Tag);
      Set_Field (Data, "message", Message);
      Set_Field (Data, "p_status", 0);
      Set_Field (Data, "no_retry", False);
      Set_Field (Data, "inbox", "https://" & Host & "/inbox");
      Set_Field (Data, "target_actor", "");
      Set_Field (Data, "keyid", "https://here.example/alice");
      Durable.Publish_Canonical
        (Queue         => Queue,
         Kind          => Stabbypossum_Spool_Envelope_Helpers.Output_Job,
         Principal_UID => "alice",
         Data          => Data,
         Logical_ID    => Logical,
         Due_Us        => Now_Us,
         Queue_ID      => ID,
         Status        => Published);
   end Publish;

   --  From tmp to ready, and dispatched: Count messages.
   procedure To_The_Door (Count : Positive; Tag : String) is
      ID : Unbounded_String;
   begin
      for I in 1 .. Count loop
         Publish (Tag & I'Image (2 .. I'Image'Last), ID);
         Check (Published = Durable.Published, Tag & ": published");
         Stabbypossum_Sanitizer_Session.Route_One
           (Session, Config, Now_Us, Cycle, Wait => 5.0);
         Stabbypossum_Sanitizer_Session.Validate_One
           (Session, Config, Now_Us, Cycle, Validated);
         declare
            Taken : Durable.Queue_Handle;
            Job : Durable.Claimed_Job;
            Claim : Durable.Business_Claim_Status;
            Done : Durable.Completion_Status;
         begin
            Durable.Take_Next (Q.V2_Ready, 5.0, Taken, Job, Claim);
            if Claim = Durable.Job_Ready then
               Durable.Dispatch (Taken, Job, Done);
               Check (Done = Durable.Completion_Succeeded,
                      Tag & ": dispatched, never held");
            else
               Check (False, Tag & ": ready gives a job");
            end if;
         end;
      end loop;
   end To_The_Door;

   Writer : J.Writer;
   Start : IO.Writer_Start;
   Started : Boolean;
begin
   if Base = "" then
      Ada.Text_IO.Put_Line ("usage: spool_lanes_memory_selftest <empty-dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      abort Writer;
      return;
   end if;

   Durable.Open_Queue
     (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
      Generation, Now_Us, Queue, Opened);
   Check (Opened = Durable.Queue_Ready, "queue opened");
   Config.Basedir := To_Unbounded_String (Base);
   Stabbypossum_Sanitizer_Session.Open (Session, Base, Generation);

   ------------------------------------------------------------------------
   --  S
   IO.Set_Server_Mode;
   declare
      ID : Unbounded_String;
   begin
      Publish ("s-early", ID);
      Check (Published = Durable.Spool_Starting and then Files ("tmp") = 0,
             "S: before the spool started, refused and nothing written");
   end;

   IO.Start_Memory (Base, Generation, Start, Started);
   Check (Started and then IO.Memory_Active, "memory states started");
   Writer.Start (Base, Start.Segment, Start.First, Start.Next_Seq,
                 Start.Holding);

   ------------------------------------------------------------------------
   --  L: a lane capped at two places.
   MQ.Set_Test_Cap (Door_Queue, 2);
   To_The_Door (4, "L");
   Check (MQ.Places (Door_Queue) = 2, "L: two at the door, its cap");
   Check (Files (Q.V2_State_Directory_Name (Room)) = 2,
          "L: two in the lane's room, as files");
   Check (MQ.Places (MQ.Ready) = 0, "L: ready held nothing");
   declare
      Found : Name_Sets.Set;
      Untouched : Boolean := True;
   begin
      Find_All (Ada.Directories.Compose
                  (Partition_Root, Q.V2_State_Directory_Name (Room)), Found);
      for Path of Found loop
         declare
            Text : Unbounded_String;
            File : Ada.Text_IO.File_Type;
            Envelope : Stabbypossum_Spool_Envelope.V2.Decoded_Envelope;
            Decoded : Stabbypossum_Spool_Envelope.V2.Envelope_Status;
            use type Stabbypossum_Spool_Envelope.V2.Envelope_Status;
         begin
            Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
            while not Ada.Text_IO.End_Of_File (File) loop
               Append (Text, Ada.Text_IO.Get_Line (File));
            end loop;
            Ada.Text_IO.Close (File);
            Stabbypossum_Spool_Envelope.V2.Decode
              (To_String (Text), Room,
               Ada.Directories.Base_Name (Path), Envelope, Decoded);
            Untouched := Untouched
              and then Decoded = Stabbypossum_Spool_Envelope.V2.Envelope_OK
              and then Stabbypossum_Spool_Envelope.V2.Retry_Count (Envelope) = 0;
         end;
      end loop;
      Check (Untouched, "L: in the room, retry count untouched");
   end;
   declare
      Held : Natural;
   begin
      Stabbypossum_Sanitizer_Session.Promote_Room
        (Session, Room, Durable.Current_Unix_Microseconds, Cycle, Held);
      Check (Held = 2 and then Cycle /= Stabbypossum_Sanitizer_Session
               .Sanitizer_Processed
               and then Files (Q.V2_State_Directory_Name (Room)) = 2,
             "L: the room passes over the outputs while the lane is full");
      --  The lane drains: its worker sends what it has.
      declare
         Item : MQ.Message;
         Got : Boolean;
         Was_Full : Boolean := False;
      begin
         IO.Note_Lane_Turn (Lane, Was_Full);
         Check (Was_Full, "L: the lane worker sees its lane at its limit");
         for I in 1 .. 2 loop
            MQ.Take (Door_Queue, Item, 0.0, Got);
            MQ.Release (Door_Queue, Item.Bytes);
         end loop;
         IO.Note_Lane_Turn (Lane, Was_Full);
         Check (not Was_Full, "L: down to half, the room woken");
      end;
      Stabbypossum_Sanitizer_Session.Promote_Room
        (Session, Room, Durable.Current_Unix_Microseconds, Cycle, Held);
      Check (Held = 0 and then MQ.Places (Door_Queue) = 2
               and then Files (Q.V2_State_Directory_Name (Room)) = 0,
             "L: the room took both back to the door");
   end;
   MQ.Set_Test_Cap (Door_Queue, MQ.Max_Messages (Door_Queue));

   ------------------------------------------------------------------------
   --  T: one sent, one deferred and back.
   declare
      Taken : Durable.Queue_Handle;
      Job : Durable.Claimed_Job;
      Claim : Durable.Business_Claim_Status;
      Done : Durable.Completion_Status;
      Held : Natural;
   begin
      Durable.Take_Next (Door, 5.0, Taken, Job, Claim);
      Check (Claim = Durable.Job_Ready, "T: the lane gives a job");
      Durable.Finish (Taken, Job, Done);
      Check (Done = Durable.Completion_Succeeded
               and then Files ("sent") = 0
               and then MQ.Places (Door_Queue) = 1,
             "T: sent ends with no file and its place given back");
      Durable.Take_Next (Door, 5.0, Taken, Job, Claim);
      Durable.Defer (Taken, Job, Now_Us, 1, Done);
      declare
         Staged : Name_Sets.Set;
      begin
         Find_All (J.Staging_Directory (Base), Staged);
         Check (Done = Durable.Completion_Succeeded
                  and then Files (Q.V2_State_Directory_Name (Room)) = 1
                  and then Staged.Is_Empty,
                "T: deferred into the room through a staging file");
      end;
      Stabbypossum_Sanitizer_Session.Promote_Room
        (Session, Room, Durable.Current_Unix_Microseconds, Cycle, Held);
      Check (MQ.Places (Door_Queue) = 1
               and then Files (Q.V2_State_Directory_Name (Room)) = 0,
             "T: the room's hour come, back at the door");
      Durable.Take_Next (Door, 5.0, Taken, Job, Claim);
      Durable.Finish (Taken, Job, Done);
      Check (Done = Durable.Completion_Succeeded
               and then MQ.Places (Door_Queue) = 0, "T: and sent");
   end;

   ------------------------------------------------------------------------
   --  B: a fan-out's batch: 100 lines handed, one wait each 64; then a
   --  batch whose writes fail three times, refused whole: its messages
   --  given back, the batch not OK, nothing queued twice.
   declare
      OK : Boolean;
      ID : Unbounded_String;
      Before : constant Natural := MQ.Places (MQ.Tmp);
      Item : MQ.Message;
      Got : Boolean;
      Seen : Name_Sets.Set;
      Twice : Boolean := False;
   begin
      IO.Begin_Batch;
      for I in 1 .. 100 loop
         Publish ("batch-" & I'Image (2 .. I'Image'Last), ID);
         exit when Published /= Durable.Published;
      end loop;
      IO.End_Batch (OK);
      Check (OK and then MQ.Places (MQ.Tmp) = Before + 100
               and then MQ.Queued (MQ.Tmp) = Before + 100,
             "B: a batch of 100: every message queued once its line was durable");
      loop
         MQ.Take (MQ.Tmp, Item, 0.0, Got);
         exit when not Got;
         Twice := Twice or else Seen.Contains (To_String (Item.Queue_ID));
         Seen.Include (To_String (Item.Queue_ID));
         MQ.Release (MQ.Tmp, Item.Bytes);
      end loop;
      Check (not Twice, "B: each once");
      for Attempt in 1 .. 3 loop
         Stabbypossum_Fault_Hang.Arm
           (Stabbypossum_Fault_Hang.Journal_Write, "", 0.0, 0.0);
      end loop;
      IO.Begin_Batch;
      for I in 1 .. 10 loop
         Publish ("refused-batch-" & I'Image (2 .. I'Image'Last), ID);
      end loop;
      IO.End_Batch (OK);
      Stabbypossum_Fault_Hang.Disarm;
      Check (not OK and then MQ.Places (MQ.Tmp) < 10,
             "B: a refused writer batch: its messages given back, not OK"
             & OK'Image & MQ.Places (MQ.Tmp)'Image
             & Stabbypossum_Fault_Hang.Ended'Image);
      loop
         MQ.Take (MQ.Tmp, Item, 0.0, Got);
         exit when not Got;
         MQ.Release (MQ.Tmp, Item.Bytes);
      end loop;
   end;

   ------------------------------------------------------------------------
   --  P: an HTTP publication past its budget.
   declare
      Logical : constant String := (1 .. 64 => 'b');
      First, Again, After : Unbounded_String;
   begin
      IO.Set_HTTP_Task;
      Stabbypossum_Fault_Hang.Arm
        (Stabbypossum_Fault_Hang.Journal_Fsync, "", 0.0, 4.0);
      Publish ("p-first", First, Logical);
      Check (Published = Durable.Try_Again
               and then MQ.Places (MQ.Tmp) = 1,
             "P: budget run out: try again, the message handed to tmp");
      Publish ("p-again", Again, Logical);
      Check (Published = Durable.Try_Again,
             "P: the same identity meanwhile: try again");
      Stabbypossum_Sanitizer_Session.Route_One
        (Session, Config, Now_Us, Cycle, Wait => 5.0);
      Check (Cycle = Stabbypossum_Sanitizer_Session.Sanitizer_Processed
               and then MQ.Places (MQ.Tmp) = 0,
             "P: tmp's worker settled it, durable, and routed it");
      Publish ("p-after", After, Logical);
      Check (Published = Durable.Already_Present,
             "P: then the identity is already present");
      Stabbypossum_Fault_Hang.Disarm;
   end;

   ------------------------------------------------------------------------
   --  W: five HTTP publications at once, the journal hung.
   declare
      Results : array (1 .. 5) of Durable.Publication_Status :=
        [others => Durable.Published];
      Refused_Before : constant Natural :=
        IO.Publications (IO.Journal_Unavailable);

      task type Publisher is
         entry Go (Index : Positive);
      end Publisher;

      task body Publisher is
         Mine : Positive;
         Q2 : Durable.Queue_Handle;
         Ok : Durable.Open_Status;
         ID : Unbounded_String;
         Data : Value := Create_Object;
      begin
         accept Go (Index : Positive) do
            Mine := Index;
         end Go;
         IO.Set_HTTP_Task;
         Durable.Open_Queue
           (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
            Generation, Now_Us, Q2, Ok);
         declare
            Message : Value := Create_Object;
         begin
            Set_Field (Message, "type", "Create");
            Set_Field (Message, "id", "https://here.example/w" & Positive'Image (Mine));
            Set_Field (Data, "message", Message);
         end;
         Set_Field (Data, "p_status", 0);
         Set_Field (Data, "no_retry", False);
         Set_Field (Data, "inbox", "https://w.example/inbox");
         Set_Field (Data, "target_actor", "");
         Set_Field (Data, "keyid", "https://here.example/alice");
         Durable.Publish_Canonical
           (Queue => Q2,
            Kind => Stabbypossum_Spool_Envelope_Helpers.Output_Job,
            Principal_UID => "alice", Data => Data,
            Logical_ID => "", Due_Us => Now_Us,
            Queue_ID => ID, Status => Results (Mine));
      end Publisher;
   begin
      Stabbypossum_Fault_Hang.Arm
        (Stabbypossum_Fault_Hang.Journal_Fsync, "", 0.0, 3.0);
      declare
         Crew : array (1 .. 5) of Publisher;
      begin
         for I in Crew'Range loop
            Crew (I).Go (I);
         end loop;
      end;
      Stabbypossum_Fault_Hang.Disarm;
      Check (IO.Journal_Waiters_Max = IO.Max_HTTP_Journal_Waiters
               and then IO.Journal_Waiters_Now = 0,
             "W: four waited at most, and all gave back their place"
             & IO.Journal_Waiters_Max'Image & IO.Journal_Waiters_Now'Image);
      for R of Results loop
         Ada.Text_IO.Put_Line ("     W result " & R'Image);
      end loop;
      Check ((for all R of Results => R = Durable.Try_Again)
               and then IO.Publications (IO.Journal_Unavailable)
                 > Refused_Before,
             "W: the fifth turned away at once, try again");
      --  What was handed over is settled and routed.
      while MQ.Places (MQ.Tmp) > 0 loop
         Stabbypossum_Sanitizer_Session.Route_One
           (Session, Config, Now_Us, Cycle, Wait => 5.0);
      end loop;
   end;

   ------------------------------------------------------------------------
   --  N: a message named before it is queued; ended, its marker is gone,
   --  and a naming that comes late does not make it again: the identity
   --  is free.
   declare
      Logical : constant String := (1 .. 64 => 'c');
      ID, Again : Unbounded_String;
      Taken : Durable.Queue_Handle;
      Job : Durable.Claimed_Job;
      Claim : Durable.Business_Claim_Status;
      Done : Durable.Completion_Status;
      Handle : IO.Partition_Handle;
      Opened_P : IO.Open_Status;
      Marker : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Partition_Root, "logical"), Logical);
      use type IO.Open_Status;
   begin
      --  What the sections before left in validation and ready ends first.
      while MQ.Places (MQ.Validation) > 0 loop
         Stabbypossum_Sanitizer_Session.Validate_One
           (Session, Config, Now_Us, Cycle, Validated);
      end loop;
      while MQ.Places (MQ.Ready) > 0 loop
         Durable.Take_Next (Q.V2_Ready, 5.0, Taken, Job, Claim);
         exit when Claim /= Durable.Job_Ready;
         Durable.Fail (Taken, Job, Now_Us, Done);
      end loop;
      Publish ("n-first", ID, Logical);
      Check (Published = Durable.Published
               and then Ada.Directories.Exists (Marker),
             "N: published, its marker named");
      Stabbypossum_Sanitizer_Session.Route_One
        (Session, Config, Now_Us, Cycle, Wait => 5.0);
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
      Durable.Take_Next (Q.V2_Ready, 5.0, Taken, Job, Claim);
      Durable.Fail (Taken, Job, Now_Us, Done);
      Check (Done = Durable.Completion_Succeeded
               and then not Ada.Directories.Exists (Marker),
             "N: ended, its marker gone");
      IO.Attach_Partition (Base, "p-g", Generation, Handle, Opened_P);
      IO.Register_Logical_Publication
        (Handle, Logical, Q.V2_Logical_Live, To_String (ID));
      Check (Opened_P = IO.Partition_Opened
               and then not Ada.Directories.Exists (Marker),
             "N: a naming that comes late does not make it again");
      Publish ("n-again", Again, Logical);
      Check (Published = Durable.Published,
             "N: the identity is free again");
      Stabbypossum_Sanitizer_Session.Route_One
        (Session, Config, Now_Us, Cycle, Wait => 5.0);
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
      Durable.Take_Next (Q.V2_Ready, 5.0, Taken, Job, Claim);
      Durable.Fail (Taken, Job, Now_Us, Done);
   end;

   ------------------------------------------------------------------------
   --  I: C2S identities.
   declare
      Key : constant String :=
        Idem.Identity ("alice", "k-1", "POST", "/api/v1/statuses", "a", False);
      Other : constant String :=
        Idem.Identity ("alice", "k-2", "POST", "/api/v1/statuses", "a", False);
      Decided : Idem.Decision;
      Made : Unbounded_String;
      Removed : Natural;
      Hour : constant Long_Long_Integer := 3_600_000_000;
   begin
      Check (Key /= "" and then Key /= Other
               and then Idem.Identity ("bob", "k-1", "POST", "/", "a", False)
                 /= Key
               and then Idem.Identity ("alice", "", "POST", "/", "a", False)
                 = ""
               and then Idem.Identity ("alice", "", "POST", "/", "a", True)
                 /= "",
             "I: a key is the account's; derived only when asked");
      Idem.Reserve (Base, Generation, "alice", Key, Decided, Made);
      Check (Decided = Idem.Fresh, "I: the first request takes it");
      Idem.Reserve (Base, Generation, "alice", Key, Decided, Made);
      Check (Decided = Idem.In_Flight, "I: a repeat meanwhile: in flight");
      Idem.Finish (Base, Generation, "alice", Key, "https://here.example/s1",
                   Long_Long_Integer (Now_Us));
      Idem.Reserve (Base, Generation, "alice", Key, Decided, Made);
      Check (Decided = Idem.Done
               and then To_String (Made) = "https://here.example/s1",
             "I: a repeat after: answered with what the first made");
      --  A second identity, ended, then taken again (pending) before
      --  the sweep: its marker is never renamed.
      Idem.Reserve (Base, Generation, "alice", Other, Decided, Made);
      Idem.Finish (Base, Generation, "alice", Other, "https://here.example/s2",
                   Long_Long_Integer (Now_Us));
      Idem.Sweep (Base, "1788361234567899-000",
                  Long_Long_Integer (Now_Us) + 3 * Hour, Removed);
      Check (Removed = 2, "I: the sweep removed both expired identities");
      Idem.Reserve (Base, Generation, "alice", Key, Decided, Made);
      Check (Decided = Idem.Fresh, "I: an expired identity is free again");
      Idem.Finish (Base, Generation, "alice", Key, "https://here.example/s3",
                   Long_Long_Integer (Now_Us));
      Idem.Reserve (Base, "1788361234567899-000", "alice", Key, Decided, Made);
      Check (Decided = Idem.Done, "I: done, before its hour");
      Idem.Abandon (Base, Generation, "alice", Key);
      Idem.Reserve (Base, Generation, "alice", Other, Decided, Made);
      Check (Decided = Idem.Fresh, "I: the other taken again, pending");
      Idem.Sweep (Base, Generation,
                  Long_Long_Integer (Now_Us) + 3 * Hour, Removed);
      Idem.Reserve (Base, Generation, "alice", Other, Decided, Made);
      Check (Decided = Idem.In_Flight,
             "I: a marker taken again is never touched by the sweep");
   end;

   --  I: two requests with one key at once: one goes ahead, the other is
   --  in flight -- one status.
   declare
      Fresh_Count : Natural := 0 with Atomic;
      Rounds_OK : Boolean := True;
   begin
      for Round in 1 .. 20 loop
         declare
            Key : constant String :=
              Idem.Identity ("alice", "race-" & Round'Image, "POST",
                             "/api/v1/statuses", "a", False);
            Got : array (1 .. 2) of Idem.Decision := [others => Idem.Done];

            task type Racer is
               entry Go (Index : Positive);
            end Racer;

            task body Racer is
               Mine : Positive;
               Made : Unbounded_String;
            begin
               accept Go (Index : Positive) do
                  Mine := Index;
               end Go;
               Idem.Reserve (Base, Generation, "alice", Key, Got (Mine), Made);
            end Racer;
         begin
            declare
               Pair : array (1 .. 2) of Racer;
            begin
               Pair (1).Go (1);
               Pair (2).Go (2);
            end;
            Rounds_OK := Rounds_OK
              and then ((Got (1) = Idem.Fresh and then Got (2) = Idem.In_Flight)
                        or else (Got (2) = Idem.Fresh
                                 and then Got (1) = Idem.In_Flight));
            Fresh_Count := Fresh_Count + 1;
         end;
      end loop;
      Check (Rounds_OK and then Fresh_Count = 20,
             "I: two requests with one key at once: one goes ahead, one is in "
             & "flight, twenty times");
   end;

   ------------------------------------------------------------------------
   --  R: replays over the places, and over a ring.
   abort Writer;
   declare
      Item : MQ.Message;
      Got : Boolean;
   begin
      for S in MQ.Memory_State loop
         loop
            MQ.Take (S, Item, 0.0, Got);
            exit when not Got;
            MQ.Release (S, Item.Bytes);
         end loop;
      end loop;
   end;
   declare
      Journal_Dir : constant String := J.Directory (Base);

      procedure Write_Journal (Count : Natural) is
         use Ada.Streams.Stream_IO;
         File : File_Type;
         Found : Name_Sets.Set;
      begin
         Find_All (Journal_Dir, Found);
         for Path of Found loop
            Ada.Directories.Delete_File (Path);
         end loop;
         Create (File, Out_File,
                 Ada.Directories.Compose
                   (Journal_Dir, "segment-0000000001.log"));
         for I in 1 .. Count loop
            declare
               V : Value := Create_Object;
               Key : Q.V2_Queue_ID_String;
               OK : Boolean;
            begin
               Durable.Reserve_Order_Key (Key, OK);
               Set_Field (V, "s", Create (Interfaces.Integer_64 (I)));
               Set_Field (V, "k", "checkpoint");
               Set_Field (V, "m", Key);
               Set_Field (V, "pt", "p-g");
               Set_Field (V, "fr", "ingress");
               Set_Field (V, "st", "ingress");
               Set_Field (V, "rs", "CHECKPOINT");
               Set_Field (V, "due", Create (Interfaces.Integer_64'(0)));
               Set_Field (V, "c", "x");
               String'Write (Stream (File), Write (V) & [ASCII.LF]);
            end;
         end loop;
         Close (File);
      end Write_Journal;

      Granted : Boolean;
   begin
      Write_Journal (5_000);
      IO.Start_Memory (Base, Generation, Start, Started);
      Check (Started and then MQ.Places (MQ.Ingress) = 5_000
               and then MQ.Queued (MQ.Ingress) = 5_000,
             "R: 5,000 in ingress, past its 4,096 places: all queued");
      MQ.Reserve (MQ.Ingress, 1, 0.0, Granted);
      Check (not Granted, "R: and ingress refuses a new place meanwhile");
      declare
         Item : MQ.Message;
         Got : Boolean;
      begin
         loop
            MQ.Take (MQ.Ingress, Item, 0.0, Got);
            exit when not Got;
            MQ.Release (MQ.Ingress, Item.Bytes);
         end loop;
      end;
      Write_Journal (10_001);
      IO.Start_Memory (Base, Generation, Start, Started);
      Check (not Started and then MQ.Places (MQ.Ingress) = 0,
             "R: more than the ring: the start fails, nothing queued");
   end;

   if Failures > 0 then
      Ada.Text_IO.Put_Line
        ("spool lanes memory selftest:" & Failures'Image & " failures");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("spool lanes memory selftest: all passed");
   end if;
end Stabbypossum_Spool_Lanes_Memory_Selftest;
