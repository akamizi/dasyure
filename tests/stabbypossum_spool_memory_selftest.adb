--  The memory states and their journal (doc/spool-memory.md).
--
--  A: the real writer task and the real moves: deliveries published into
--     tmp (memory) go into validation, ready and out to their lanes'
--     doors (memory, doc/spool-memory.md "Egress and tmp in memory");
--     nothing is written into any of their folders, no staging file is
--     left, every id published reaches the door its host names; a
--     control an earlier release left in ready's folder is taken into
--     ready's queue by Drain_Legacy and its file removed.
--  B: a stop at each instruction of a crossing, written as the disk would
--     hold it -- the lines of 1.4.31, when tmp and the lanes were folders,
--     which the replay must still read -- then the start-up: Enter durable with its source file still
--     there (the file goes, the message is in memory); Enter cut short
--     (the file stays, nothing in memory); Gone durable with its staging
--     file (renamed into its folder); a staging file no Gone names (it
--     goes, the message stays in memory); a line the table forbids
--     (refused, the message stays where it was); an End (gone).  Each
--     message is found in exactly one place.  The journal is one segment
--     after the start, and a second start finds the same.
--  E: a move between two memory states whose journal batch is refused
--     whole did not happen: the message stays in its source, the target
--     never had it; then it moves, ends in a folder, the process stops,
--     and the start finds it in that folder only, nowhere in memory.
--  C: the places bound a state; a state filled to its limit empties in
--     order; the watchdog's verdict; a line handed is
--     durable within ten seconds (a wait, not a speed: it returns when the line is).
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

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Fault_Hang;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_IO.V2;
with Stabbypossum_Spool_Journal;
with Stabbypossum_Spool_Queues;
with Stabbypossum_Spool_Validator;
with Stabbypossum_Spool_Watchdog;

procedure Stabbypossum_Spool_Memory_Selftest is
   package Durable renames Stabbypossum_Durable_Spool.V2;
   package IO renames Stabbypossum_Spool_IO.V2;
   package Q renames Stabbypossum_Spool_Helpers;
   package J renames Stabbypossum_Spool_Journal;
   package MQ renames Stabbypossum_Spool_Queues;

   use type Durable.Business_Claim_Status;
   use type Durable.Completion_Status;
   use type Durable.Open_Status;
   use type Durable.Publication_Status;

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

   --  Every file named Name under Dir, at any depth.
   procedure Find_All
     (Dir : String; Name : String; Found : in out Name_Sets.Set)
   is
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
            Find_All (Full_Name (Item), Name, Found);
         elsif Kind (Item) = Ordinary_File
           and then (Name = "" or else Simple_Name (Item) = Name)
         then
            Found.Include (Full_Name (Item));
         end if;
      end loop;
      End_Search (Search);
   end Find_All;

   function Find (Folder : String; Name : String) return String is
      Found : Name_Sets.Set;
   begin
      Find_All (Ada.Directories.Compose (Partition_Root, Folder), Name, Found);
      return (if Found.Is_Empty then "" else Found.First_Element);
   end Find;

   function Count (Dir : String) return Natural is
      Found : Name_Sets.Set;
   begin
      Find_All (Dir, "", Found);
      return Natural (Found.Length);
   end Count;

   function Relative (Path : String) return String is
     (Path (Path'First + Base'Length + 1 .. Path'Last));

   --  Where a control of Queue_ID lies in a flat folder of p-g.
   function Flat_Path (Folder, Queue_ID : String) return String is
      Meta : constant Q.V2_Queue_ID_Metadata := Q.Parse_V2_Queue_ID (Queue_ID);
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose
           (Ada.Directories.Compose (Partition_Root, Folder),
            [Q.V2_Shard (Meta.Timestamp_Us, Meta.Sequence)]),
         Queue_ID & ".json");
   end Flat_Path;

   --  A control file an earlier release left in a flat folder.
   function Make_File
     (Folder, Queue_ID : String; Content : String := "{}") return String
   is
      use Ada.Streams.Stream_IO;
      Path : constant String := Flat_Path (Folder, Queue_ID);
      File : File_Type;
   begin
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      Create (File, Out_File, Path);
      String'Write (Stream (File), Content);
      Close (File);
      return Path;
   end Make_File;

   --  A fresh queue id, as a publication takes one.
   function Fresh_ID return Unbounded_String is
      Key : Q.V2_Queue_ID_String;
      OK : Boolean;
   begin
      Durable.Reserve_Order_Key (Key, OK);
      return To_Unbounded_String (Key);
   end Fresh_ID;

   --  What the queues hold now, emptied: "state:queue-id" each.
   --  How many messages the last Drain took: a message queued twice
   --  counts twice.
   Drained_Count : Natural := 0;

   function Drain return Name_Sets.Set is
      Seen : Name_Sets.Set;
      Item : MQ.Message;
      Got  : Boolean;
   begin
      Drained_Count := 0;
      for State in MQ.Memory_State loop
         loop
            MQ.Take (State, Item, 0.0, Got);
            exit when not Got;
            Drained_Count := Drained_Count + 1;
            Seen.Include (MQ.Memory_State'Image (State) & ":"
                          & To_String (Item.Queue_ID));
            Seen.Include ("PAYLOAD:" & To_String (Item.Queue_ID) & ":"
                          & To_String (Item.Payload));
            MQ.Release (State, Item.Bytes);
         end loop;
      end loop;
      return Seen;
   end Drain;

   procedure Append_Line (Text : String; Complete : Boolean := True) is
      use Ada.Streams.Stream_IO;
      Found : Name_Sets.Set;
      File : File_Type;
   begin
      Find_All (J.Directory (Base), "", Found);
      declare
         Last : Unbounded_String;
      begin
         for Path of Found loop
            if Ada.Directories.Simple_Name (Path)'Length > 8
              and then Ada.Directories.Simple_Name (Path) (1 .. 8) = "segment-"
            then
               Last := To_Unbounded_String (Path);
            end if;
         end loop;
         Open (File, Append_File, To_String (Last));
         String'Write (Stream (File),
                       Text & (if Complete then [ASCII.LF] else ""));
         Close (File);
      end;
   end Append_Line;

   Next_Seq : Long_Long_Integer := 1_000_000;

   function Line
     (Kind, Queue_ID, From, To, Reason : String;
      Payload : String := ""; Source : String := "";
      Target : String := ""; Staging : String := "";
      Numbered : Boolean := True) return String
   is
      V : Value := Create_Object;
   begin
      if Numbered then
         Next_Seq := Next_Seq + 1;
         Set_Field (V, "s", Create (Interfaces.Integer_64 (Next_Seq)));
      end if;
      Set_Field (V, "k", Kind);
      Set_Field (V, "m", Queue_ID);
      Set_Field (V, "pt", "p-g");
      Set_Field (V, "fr", From);
      Set_Field (V, "st", To);
      Set_Field (V, "rs", Reason);
      Set_Field (V, "due", Create (Interfaces.Integer_64'(0)));
      if Payload /= "" then
         Set_Field (V, "c", Payload);
      end if;
      if Source /= "" then
         Set_Field (V, "src", Source);
      end if;
      if Target /= "" then
         Set_Field (V, "tg", Target);
      end if;
      if Staging /= "" then
         Set_Field (V, "sg", Staging);
      end if;
      return Write (V);
   end Line;

   Queue : Durable.Queue_Handle;
   Opened : Durable.Open_Status;
   Published : Durable.Publication_Status;

   procedure Publish
     (Inbox : String; Tag : String; ID : out Unbounded_String;
      Logical : String := "";
      Expect : Durable.Publication_Status := Durable.Published)
   is
      Data : Value := Create_Object;
      Message : Value := Create_Object;
   begin
      Set_Field (Message, "type", "Create");
      Set_Field (Message, "id", "https://here.example/" & Tag);
      Set_Field (Data, "message", Message);
      Set_Field (Data, "p_status", 0);
      Set_Field (Data, "no_retry", False);
      Set_Field (Data, "inbox", Inbox);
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
      Check (Published = Expect,
             Tag & " published: " & Durable.Publication_Status'Image (Published));
   end Publish;

   Writer : J.Writer;
   Start : IO.Writer_Start;
   Started : Boolean;
   Config : Stabbypossum_Server_Config.Server_Config;
   Session : Stabbypossum_Sanitizer_Session.Session;
   Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
   Validated : Stabbypossum_Spool_Validator.Validator_Result;
   Hosts : constant array (1 .. 2) of Unbounded_String :=
     [To_Unbounded_String ("lane-one.example"),
      To_Unbounded_String ("lane-two.example")];
   IDs : array (1 .. 12) of Unbounded_String;
   Legacy_ID : Unbounded_String;
   Rewritten_ID : Unbounded_String;
   Refused_ID : Unbounded_String;
   Terminal_Dir : constant String :=
     Q.V2_State_Directory_Name (Q.V2_Terminal);
begin
   if Base = "" then
      Ada.Text_IO.Put_Line ("usage: spool_memory_selftest <empty-dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      abort Writer;
      return;
   end if;

   Durable.Open_Queue
     (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
      Generation, Now_Us, Queue, Opened);
   Check (Opened = Durable.Queue_Ready, "queue opened");

   ------------------------------------------------------------------------
   --  A
   IO.Start_Memory (Base, Generation, Start, Started);
   Check (Started and then IO.Memory_Active, "A: memory states started");
   Writer.Start (Base, Start.Segment, Start.First, Start.Next_Seq,
                 Start.Holding);

   for I in IDs'Range loop
      Publish ("https://" & To_String (Hosts (1 + I mod 2)) & "/inbox",
               "memory-" & I'Image (2 .. I'Image'Last), IDs (I));
   end loop;

   Check (MQ.Places (MQ.Tmp) = IDs'Length
            and then Count (Ada.Directories.Compose (Partition_Root, "tmp")) = 0,
          "A: the publications are in tmp's queue, no file written");
   Config.Basedir := To_Unbounded_String (Base);
   Stabbypossum_Sanitizer_Session.Open (Session, Base, Generation);
   for I in IDs'Range loop
      Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
   end loop;
   Check (MQ.Places (MQ.Tmp) = 0, "A: tmp emptied into validation");
   Check (Count (Ada.Directories.Compose (Partition_Root, "validation")) = 0,
          "A: nothing written into validation's folder");
   Check (MQ.Places (MQ.Validation) = IDs'Length,
          "A: twelve messages in validation's queue");

   for I in IDs'Range loop
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
   end loop;
   Check (MQ.Places (MQ.Validation) = 0 and then MQ.Places (MQ.Ready) = IDs'Length,
          "A: validation moved all twelve into ready");
   Check (Count (Ada.Directories.Compose (Partition_Root, "ready")) = 0,
          "A: nothing written into ready's folder");

   for I in IDs'Range loop
      declare
         Taken : Durable.Queue_Handle;
         Job : Durable.Claimed_Job;
         Claim : Durable.Business_Claim_Status;
         Done : Durable.Completion_Status;
      begin
         Durable.Take_Next (Q.V2_Ready, 10.0, Taken, Job, Claim);
         Check (Claim = Durable.Job_Ready, "A: ready gives a job");
         if Claim = Durable.Job_Ready then
            Check (Durable.Needs_Dispatch (Job), "A: a delivery is dispatched");
            Durable.Dispatch (Taken, Job, Done);
            Check (Done = Durable.Completion_Succeeded, "A: dispatched");
         end if;
      end;
   end loop;
   Check (MQ.Places (MQ.Ready) = 0, "A: ready gave back every place");
   declare
      All_There : Boolean := True;
      At_Doors : Name_Sets.Set;
      Item : MQ.Message;
      Got : Boolean;
      No_File : Boolean := True;
   begin
      for Lane in MQ.Lane_State loop
         loop
            MQ.Take (Lane, Item, 0.0, Got);
            exit when not Got;
            At_Doors.Include (MQ.Name (Lane) & ":" & To_String (Item.Queue_ID));
            MQ.Release (Lane, Item.Bytes);
         end loop;
         No_File := No_File and then
           Count (Ada.Directories.Compose (Partition_Root, MQ.Name (Lane))) = 0;
      end loop;
      for I in IDs'Range loop
         declare
            Host : constant String := To_String (Hosts (1 + I mod 2));
            Lane : constant Q.V2_Lane := Q.V2_Lane_Of_Host (Host);
         begin
            All_There := All_There and then At_Doors.Contains
              (Q.V2_State_Directory_Name (Q.V2_Egress_Of (Lane)) & ":"
               & To_String (IDs (I)));
         end;
      end loop;
      Check (All_There and then Natural (At_Doors.Length) = IDs'Length,
             "A: every id published is in the queue of the door its host names");
      Check (No_File, "A: no file at any lane's door");
   end;
   Check (Count (J.Staging_Directory (Base)) = 0, "A: no staging file left");

   --  An earlier release's control in ready's folder.
   declare
      Cursor : IO.Legacy_Cursor;
      Moved : Natural;
      Done : Boolean;
   begin
      Publish ("https://lane-one.example/inbox", "memory-legacy", Legacy_ID);
      --  Out of tmp's queue, into ready's folder, as an earlier release
      --  left it.
      declare
         Item : MQ.Message;
         Got : Boolean;
         Path : Unbounded_String;
      begin
         MQ.Take (MQ.Tmp, Item, 0.0, Got);
         MQ.Release (MQ.Tmp, Item.Bytes);
         Path := To_Unbounded_String
           (Make_File ("ready", To_String (Item.Queue_ID),
                       To_String (Item.Payload)));
         Check (Got and then To_String (Item.Queue_ID) = To_String (Legacy_ID)
                  and then Ada.Directories.Exists (To_String (Path)),
                "A: a control left in ready's folder");
      end;
      IO.Drain_Legacy (Cursor, Q.V2_Ready, 64, Moved, Done);
      Check (Moved = 1 and then Done, "A: the legacy control taken into ready");
      Check (Find ("ready", To_String (Legacy_ID) & ".json") = "",
             "A: its file removed once its line was durable");
      Check (Drain.Contains ("READY:" & To_String (Legacy_ID)),
             "A: and it is in ready's queue");
   end;

   --  D: a logical identity is taken while its message is in memory,
   --  where no file shows it, and free again once the message ended.
   declare
      Logical : constant String := (1 .. 64 => 'd');
      First_ID, Second_ID, Third_ID : Unbounded_String;
      Taken : Durable.Queue_Handle;
      Job : Durable.Claimed_Job;
      Claim : Durable.Business_Claim_Status;
      Done : Durable.Completion_Status;
   begin
      Publish ("https://lane-one.example/inbox", "d-first", First_ID, Logical);
      Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
      Check (Find ("tmp", To_String (First_ID) & ".json") = ""
               and then MQ.Places (MQ.Validation) = 1,
             "D: the first is in validation's queue, no file of it anywhere");
      Publish ("https://lane-one.example/inbox", "d-again", Second_ID, Logical,
               Expect => Durable.Already_Present);
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
      Publish ("https://lane-one.example/inbox", "d-again-in-ready", Second_ID,
               Logical, Expect => Durable.Already_Present);
      Durable.Take_Next (Q.V2_Ready, 10.0, Taken, Job, Claim);
      Check (Claim = Durable.Job_Ready, "D: the first taken from ready");
      Durable.Fail (Taken, Job, Now_Us, Done);
      Check (Done = Durable.Completion_Succeeded, "D: the first ended in terminal");
      Publish ("https://lane-one.example/inbox", "d-after-end", Third_ID, Logical);
      Check (MQ.Places (MQ.Tmp) = 1,
             "D: once it ended, the same identity is taken in again");
      --  And it goes through to its end too, leaving tmp as it was.
      Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
      Durable.Take_Next (Q.V2_Ready, 10.0, Taken, Job, Claim);
      Durable.Fail (Taken, Job, Now_Us, Done);
      Check (Done = Durable.Completion_Succeeded
               and then MQ.Places (MQ.Ready) = 0
               and then MQ.Places (MQ.Validation) = 0,
             "D: the second arrival ended as well");
   end;

   --  E: the move validation -> ready, its batch refused whole (three
   --  failed writes, the file cut back), did not happen.
   declare
      Taken : Durable.Queue_Handle;
      Job : Durable.Claimed_Job;
      Claim : Durable.Business_Claim_Status;
      Done : Durable.Completion_Status;
   begin
      Publish ("https://lane-one.example/inbox", "e-refused", Refused_ID);
      Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
      Check (MQ.Places (MQ.Validation) = 1 and then MQ.Places (MQ.Ready) = 0,
             "E: the message in validation's queue");
      for Attempt in 1 .. 3 loop
         Stabbypossum_Fault_Hang.Arm
           (Stabbypossum_Fault_Hang.Journal_Write, "", 0.0, 0.0);
      end loop;
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
      Stabbypossum_Fault_Hang.Disarm;
      Check (Stabbypossum_Fault_Hang.Ended = 3,
             "E: the three writes of the batch failed");
      Check (MQ.Places (MQ.Validation) = 1 and then MQ.Places (MQ.Ready) = 0,
             "E: a refused move did not happen: in validation, not in ready");
      Stabbypossum_Sanitizer_Session.Validate_One
        (Session, Config, Now_Us, Cycle, Validated);
      Check (MQ.Places (MQ.Validation) = 0 and then MQ.Places (MQ.Ready) = 1,
             "E: the move tried again and done");
      Durable.Take_Next (Q.V2_Ready, 10.0, Taken, Job, Claim);
      Check (Claim = Durable.Job_Ready, "E: taken from ready");
      Durable.Fail (Taken, Job, Now_Us, Done);
      Check (Done = Durable.Completion_Succeeded
               and then MQ.Places (MQ.Ready) = 0
               and then Find (Terminal_Dir, To_String (Refused_ID) & ".json") /= "",
             "E: ended in terminal's folder");
   end;

   --  A payload replaced in memory is a rewrite line, durable before the
   --  replace says it is done: the sanitizer counts its attempt so.
   declare
      Partition : IO.Partition_Handle;
      Job : IO.Physical_Job;
      Got : Boolean;
      Replaced : IO.Transition_Status;
      use type IO.Transition_Status;
   begin
      Publish ("https://lane-one.example/inbox", "memory-rewrite", Rewritten_ID);
      Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
      IO.Take (Q.V2_Validation, 10.0, Partition, Job, Got);
      Check (Got and then IO.Queue_ID (Job) = To_String (Rewritten_ID),
             "A: the message to rewrite taken from validation");
      IO.Replace_Claimed (Partition, Job, "rewritten-payload", Replaced);
      Check (Replaced = IO.Transition_Succeeded
               and then IO.Payload (Job) = "rewritten-payload",
             "A: a replace in memory succeeds once its line is durable");
      IO.Abandon (Partition, Job);
      Check (not IO.Is_Claimed (Job), "A: given back, not held");
   end;

   --  C: a line handed is durable within ten seconds.
   declare
      Ticket : Long_Long_Integer;
      Accepted : Boolean;
      Settled : J.Outcome;
      use type J.Outcome;
   begin
      J.Submit (Line ("done", "1788361234567801-000", "ready", "egress-1",
                      "V2_DISPATCH_REMOTE", Numbered => False),
                0, False, 10.0, Ticket, Accepted);
      J.Await (Ticket, 10.0, Settled);
      Check (Accepted and then Settled = J.Durable_Line,
             "C: a line handed is durable within ten seconds");
   end;

   --  The process stops here: the writer goes, the queues are what a
   --  new process would not have.
   abort Writer;
   declare
      Left : constant Name_Sets.Set := Drain;
   begin
      Check (Natural (Left.Length) = 2
               and then Left.Contains ("VALIDATION:" & To_String (Rewritten_ID))
               and then Left.Contains
                 ("PAYLOAD:" & To_String (Rewritten_ID) & ":rewritten-payload"),
             "A: only the rewritten message left in memory, with its new payload");
   end;

   ------------------------------------------------------------------------
   --  B: stops at every instruction of a crossing, then a start.
   declare
      Enter_Kept, Enter_Torn, Gone_Staged, Stray_Staging, Forbidden, Ended,
      Orphan :
        Unbounded_String;
      Enter_Source, Torn_Source, Gone_Target, Stray_Path, Gone_Staging :
        Unbounded_String;
      Lane_Door : constant String :=
        Q.V2_State_Directory_Name
          (Q.V2_Egress_Of (Q.V2_Lane_Of_Host ("lane-one.example")));
   begin
      Enter_Kept := Fresh_ID;
      Enter_Torn := Fresh_ID;
      Gone_Staged := Fresh_ID;
      Stray_Staging := Fresh_ID;
      Forbidden := Fresh_ID;
      Ended := Fresh_ID;
      Orphan := Fresh_ID;
      Enter_Source := To_Unbounded_String
        (Make_File ("tmp", To_String (Enter_Kept)));
      Torn_Source := To_Unbounded_String
        (Make_File ("tmp", To_String (Enter_Torn)));

      --  Enter durable, the source not removed yet.
      Append_Line (Line ("enter", To_String (Enter_Kept), "tmp", "validation",
                         "V2_PUBLISH_TRUSTED_READY", "payload-1",
                         Source => Relative (To_String (Enter_Source))));
      --  Gone durable, its staging file not renamed yet: the message
      --  came in, moved to ready, and was leaving for its door.
      declare
         Path : constant String := Make_File ("tmp", To_String (Gone_Staged));
         Staging : constant String :=
           Ada.Directories.Compose (J.Staging_Directory (Base),
                                    To_String (Gone_Staged) & ".json");
         Door_Dir : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (Partition_Root, Lane_Door),
              Ada.Directories.Simple_Name
                (Ada.Directories.Containing_Directory (Path)));
      begin
         Gone_Target := To_Unbounded_String
           (Ada.Directories.Compose (Door_Dir, To_String (Gone_Staged) & ".json"));
         Gone_Staging := To_Unbounded_String (Staging);
         Append_Line (Line ("enter", To_String (Gone_Staged), "tmp", "validation",
                            "V2_PUBLISH_TRUSTED_READY", "payload-3",
                            Source => Relative (Path)));
         Ada.Directories.Delete_File (Path);
         Append_Line (Line ("move", To_String (Gone_Staged), "validation", "ready",
                            "V2_VALIDATE_PASSED", "payload-3"));
         Ada.Directories.Create_Path (J.Staging_Directory (Base));
         Ada.Directories.Copy_File (To_String (Enter_Source) & "", Staging);
         Append_Line (Line ("gone", To_String (Gone_Staged), "ready", Lane_Door,
                            "V2_DISPATCH_REMOTE",
                            Target => Relative (To_String (Gone_Target)),
                            Staging => Relative (Staging)));
      end;
      --  A staging file written, its Gone line never: still in ready.
      declare
         Path : constant String := Make_File ("tmp", To_String (Stray_Staging));
      begin
         Stray_Path := To_Unbounded_String
           (Ada.Directories.Compose (J.Staging_Directory (Base),
                                     To_String (Stray_Staging) & ".json"));
         Append_Line (Line ("enter", To_String (Stray_Staging), "tmp", "validation",
                            "V2_PUBLISH_TRUSTED_READY", "payload-4",
                            Source => Relative (Path)));
         Ada.Directories.Delete_File (Path);
         Append_Line (Line ("move", To_String (Stray_Staging), "validation", "ready",
                            "V2_VALIDATE_PASSED", "payload-4"));
         Ada.Directories.Copy_File
           (To_String (Enter_Source), To_String (Stray_Path));
      end;
      --  A line the table forbids: validation -> local for "passed".
      declare
         Path : constant String := Make_File ("tmp", To_String (Forbidden));
      begin
         Append_Line (Line ("enter", To_String (Forbidden), "tmp", "validation",
                            "V2_PUBLISH_TRUSTED_READY", "payload-5",
                            Source => Relative (Path)));
         Ada.Directories.Delete_File (Path);
         Append_Line (Line ("move", To_String (Forbidden), "validation", "local",
                            "V2_VALIDATE_PASSED", "payload-5"));
      end;
      --  Ended in delivered.
      declare
         Path : constant String := Make_File ("tmp", To_String (Ended));
      begin
         Append_Line (Line ("enter", To_String (Ended), "tmp", "validation",
                            "V2_PUBLISH_TRUSTED_READY", "payload-6",
                            Source => Relative (Path)));
         Ada.Directories.Delete_File (Path);
         Append_Line (Line ("move", To_String (Ended), "validation", "ready",
                            "V2_VALIDATE_PASSED", "payload-6"));
         Append_Line (Line ("end", To_String (Ended), "ready", "delivered",
                            "V2_DELIVERY_DELIVERED"));
      end;
      --  Its earlier lines were in a segment since removed: the move line,
      --  a record, is all that is left of it, and it is in ready.
      declare
         Path : constant String := Make_File ("tmp", To_String (Orphan));
      begin
         Ada.Directories.Delete_File (Path);
         Append_Line (Line ("move", To_String (Orphan), "validation", "ready",
                            "V2_VALIDATE_PASSED", "payload-7"));
      end;
      --  A marker naming the orphan, alive in ready.
      declare
         Logical_Dir : constant String :=
           Ada.Directories.Compose (Partition_Root, "logical");
         procedure Marker (Name, Content : String) is
            use Ada.Streams.Stream_IO;
            File : File_Type;
         begin
            Ada.Directories.Create_Path (Logical_Dir);
            Create (File, Out_File, Ada.Directories.Compose (Logical_Dir, Name));
            String'Write (Stream (File), Content);
            Close (File);
         end Marker;
      begin
         Marker ((1 .. 64 => 'a'), To_String (Orphan));
      end;
      --  Enter cut short by the stop: no newline.
      Append_Line (Line ("enter", To_String (Enter_Torn), "tmp", "validation",
                         "V2_PUBLISH_TRUSTED_READY", "payload-2",
                         Source => Relative (To_String (Torn_Source))),
                   Complete => False);

      for Round in 1 .. 2 loop
         IO.Start_Memory (Base, Generation, Start, Started);
         Check (Started, "B: start" & Round'Image);
         declare
            Live : constant Name_Sets.Set := Drain;
            Tag : constant String := " (start" & Round'Image & ")";
         begin
            Check (Live.Contains ("VALIDATION:" & To_String (Enter_Kept))
                     and then not Ada.Directories.Exists (To_String (Enter_Source)),
                   "B: Enter durable -> in memory, its source file gone" & Tag);
            Check (Ada.Directories.Exists (To_String (Torn_Source))
                     and then not Live.Contains
                       ("VALIDATION:" & To_String (Enter_Torn)),
                   "B: Enter cut short -> still in tmp, not in memory" & Tag);
            Check (Ada.Directories.Exists (To_String (Gone_Target))
                     and then not Ada.Directories.Exists (To_String (Gone_Staging))
                     and then not Live.Contains
                       ("READY:" & To_String (Gone_Staged)),
                   "B: a 1.4.31 Gone into a lane -> renamed into the lane's "
                   & "legacy folder, not in memory" & Tag);
            Check (not Ada.Directories.Exists (To_String (Stray_Path))
                     and then Live.Contains ("READY:" & To_String (Stray_Staging)),
                   "B: staging without Gone -> removed, still in ready" & Tag);
            Check (Live.Contains ("VALIDATION:" & To_String (Forbidden))
                     and then not Live.Contains ("LOCAL:" & To_String (Forbidden)),
                   "B: a forbidden line refused, the message where it was" & Tag);
            Check (not (for some S of Live => S'Length > 20
                          and then S (S'Last - 19 .. S'Last) = To_String (Ended)),
                   "B: ended -> nowhere in memory" & Tag);
            Check (Live.Contains ("READY:" & To_String (Legacy_ID)),
                   "B: the legacy control taken in A is in ready" & Tag);
            Check (Live.Contains
                     ("PAYLOAD:" & To_String (Rewritten_ID) & ":rewritten-payload"),
                   "B: the rewrite line gives back the new payload" & Tag);
            --  Each live message once in a queue, and its payload.
            Check (Live.Contains ("READY:" & To_String (Orphan)),
                   "B: a move whose earlier lines are gone keeps its message" & Tag);
            Check (Ada.Directories.Exists
                     (Ada.Directories.Compose
                        (Ada.Directories.Compose (Partition_Root, "logical"),
                         (1 .. 64 => 'a'))),
                   "B: the marker of a live message kept" & Tag);
            Check (not (for some S of Live => S'Length > 20
                          and then S (S'Last - 19 .. S'Last) = To_String (Refused_ID))
                     and then Find (Terminal_Dir, To_String (Refused_ID) & ".json") /= "",
                   "E: after the stop, in terminal's folder only" & Tag);
            --  The six of B, and the twelve A put at their lanes' doors,
            --  which are queues now and live in the journal.
            Check (Natural (Live.Length) = 36 and then Drained_Count = 18,
                   "B: exactly the eighteen live messages, each once" & Tag);
            Check ((for all I in IDs'Range =>
                      Live.Contains
                        (MQ.Memory_State'Image
                           (MQ.Memory_State'Val
                              (MQ.Memory_State'Pos (MQ.Egress_0)
                               + Natural (Q.V2_Lane_Of_Host
                                   (To_String (Hosts (1 + I mod 2))))))
                         & ":" & To_String (IDs (I)))),
                   "B: each of A's deliveries at its lane's door again" & Tag);
            Check (Count (J.Directory (Base)) = 1,
                   "B: the journal is one segment after the start" & Tag);
         end;
      end loop;
   end;

   ------------------------------------------------------------------------
   --  C
   declare
      Granted : Boolean;
      Taken : Natural := 0;
   begin
      for I in 1 .. MQ.Max_Messages (MQ.Ingress) + 1 loop
         MQ.Reserve (MQ.Ingress, 10, 0.0, Granted);
         exit when not Granted;
         Taken := Taken + 1;
      end loop;
      Check (Taken = MQ.Max_Messages (MQ.Ingress),
             "C: ingress refuses a place past its bound");
      for I in 1 .. Taken loop
         MQ.Release (MQ.Ingress, 10);
      end loop;
      Check (MQ.Places (MQ.Ingress) = 0, "C: places given back");
   end;

   --  C: a state filled to its limit gives its messages back in the
   --  order they went in, each once.
   declare
      Granted, Got : Boolean;
      Item : MQ.Message;
      In_Order : Boolean := True;
      Limit : constant Positive := MQ.Max_Messages (MQ.Validation);
   begin
      for I in 1 .. Limit loop
         MQ.Reserve (MQ.Validation, 1, 0.0, Granted);
         exit when not Granted;
         MQ.Put (MQ.Validation,
                 (Queue_ID => To_Unbounded_String (I'Image), others => <>));
      end loop;
      Check (MQ.Queued (MQ.Validation) = Limit,
             "C: validation filled to its limit");
      for I in 1 .. Limit loop
         MQ.Take (MQ.Validation, Item, 0.0, Got);
         In_Order := In_Order and then Got
           and then To_String (Item.Queue_ID) = I'Image;
         MQ.Release (MQ.Validation, 1);
      end loop;
      MQ.Take (MQ.Validation, Item, 0.0, Got);
      Check (In_Order and then not Got and then MQ.Places (MQ.Validation) = 0,
             "C: emptied in the order filled, each once, nothing left");
   end;
   Check (Stabbypossum_Spool_Watchdog.Stalled (1, 60.0)
            and then not Stabbypossum_Spool_Watchdog.Stalled (0, 600.0)
            and then not Stabbypossum_Spool_Watchdog.Stalled (5, 59.0),
          "C: the watchdog's verdict: backlog and a minute without progress");

   if Failures > 0 then
      Ada.Text_IO.Put_Line ("spool memory selftest:" & Failures'Image & " failures");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("spool memory selftest: all passed");
   end if;
end Stabbypossum_Spool_Memory_Selftest;
