--  One worker walks every partition of the local folder.  A Home with
--  forty purge deletes does not hold another user's Home: one pass
--  takes the other's only entry, and a turn of the first, not all of it.
--  The purge itself only queues retention actions; the local worker turns
--  them into the deletes.

with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;

with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Local_Delivery; use Dasyure_Local_Delivery;
with Dasyure_Durable_Spool.V2;
with Dasyure_Queue;
with Dasyure_Sanitizer_Session;
with Dasyure_Spool_V2_Runtime;
with Dasyure_Server_Config;
with Dasyure_Spool_Helpers;
with Dasyure_Spool_Validator;
with Dasyure_Storage;

procedure Dasyure_Spool_Turn_Selftest is
   use type Ada.Calendar.Time;
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   --  Read once: a key read from the clock at every call changed when a
   --  second ticked between two calls meant to name the same moment.
   Now_Seconds : constant Long_Long_Integer :=
     Long_Long_Integer
       (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock));

   --  A queue id of the moment Days_Ago days ago, as entry keys are.
   function Key (Days_Ago : Natural; Sequence : Natural) return String is
      Micros : constant Long_Long_Integer :=
        (Now_Seconds - Long_Long_Integer (Days_Ago) * 86_400) * 1_000_000
        + Long_Long_Integer (Sequence);
      Image : constant String :=
        Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Micros), Ada.Strings.Both);
   begin
      return Ada.Strings.Fixed.Tail (Image, 16, '0') & "-000";
   end Key;

   Config : Dasyure_Server_Config.Server_Config;

   function ISO (Days_Ago : Natural) return String is
     (Ada.Calendar.Formatting.Image
        (Ada.Calendar.Clock - Duration (Days_Ago) * 86_400.0)
      (1 .. 10) & "T00:00:00.000Z");

   procedure Put
     (Target : Delivery_Target; ID : String;
      Days_Ago, Post_Days_Ago, Sequence : Natural) is
      Projection : Dasyure_JSON.Value := Create_Object;
      Object     : Dasyure_JSON.Value := Create_Object;
      Mutation   : Timeline_Mutation;
      Decode     : Decode_Status;
      Applied    : Apply_Status;
   begin
      Set_Field (Projection, "id", ID);
      Set_Field (Projection, "uri", ID);
      Set_Field (Projection, "created_at", ISO (Post_Days_Ago));
      Set_Field (Object, "id", ID);
      Set_Field (Object, "type", "Note");
      Set_Field (Object, "attributedTo", "https://remote.example/users/bob");
      Set_Field (Object, "content", "old");
      Check (Dasyure_Storage.Overwrite_Object (Config, ID, Object),
             "store " & ID);
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Key (Days_Ago, Sequence),
         Mutation_Key    => Key (Days_Ago, Sequence),
         Entry_ID        => ID,
         Object_ID       => ID,
         Revision        => String'(GNAT.SHA256.Digest (Write (Projection))),
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode);
      Check (Decode = Decode_OK, "decode " & ID);
      Apply (Target, Mutation, Applied);
      Check (Applied = Mutation_Applied, "apply " & ID & " " & Apply_Status'Image (Applied));
   end Put;

   --  Jobs of one kind anywhere under Base's spool.
   function Count_Json (Base : String; Needle : String) return Natural is
      Count : Natural := 0;
      procedure Walk (Path : String) is
         Search : Ada.Directories.Search_Type;
         Item   : Ada.Directories.Directory_Entry_Type;
         use type Ada.Directories.File_Kind;
      begin
         Ada.Directories.Start_Search (Search, Path, "*");
         while Ada.Directories.More_Entries (Search) loop
            Ada.Directories.Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Ada.Directories.Simple_Name (Item);
            begin
               if Name /= "." and then Name /= ".." then
                  if Ada.Directories.Kind (Item) = Ada.Directories.Directory then
                     Walk (Ada.Directories.Full_Name (Item));
                  elsif Ada.Strings.Fixed.Index (Name, ".json") > 0
                  then
                     declare
                        F    : Ada.Text_IO.File_Type;
                        Line : Unbounded_String;
                     begin
                        Ada.Text_IO.Open (F, Ada.Text_IO.In_File, Ada.Directories.Full_Name (Item));
                        while not Ada.Text_IO.End_Of_File (F) loop
                           Append (Line, Ada.Text_IO.Get_Line (F));
                        end loop;
                        Ada.Text_IO.Close (F);
                        if Ada.Strings.Fixed.Index (To_String (Line), Needle) > 0 then
                           Count := Count + 1;
                        end if;
                     end;
                  end if;
               end if;
            end;
         end loop;
         Ada.Directories.End_Search (Search);
      end Walk;
      Spool : constant String := Base;
   begin
      if Ada.Directories.Exists (Spool) then
         Walk (Spool);
      end if;
      return Count;
   end Count_Json;

   use type Dasyure_Local_Delivery.Live_Count_Status;
   use type Dasyure_Sanitizer_Session.Cycle_Status;

   --  Move every control waiting in tmp to the folder its envelope names.
   procedure Route_All
     (Router : in out Dasyure_Sanitizer_Session.Session;
      Config : Dasyure_Server_Config.Server_Config)
   is
      Cycle : Dasyure_Sanitizer_Session.Cycle_Status;
   begin
      for Pass in 1 .. 2000 loop
         Dasyure_Sanitizer_Session.Route_One
           (Router, Config,
            Dasyure_Durable_Spool.V2.Current_Unix_Microseconds, Cycle);
         exit when Cycle = Dasyure_Sanitizer_Session.Sanitizer_Idle;
      end loop;
   end Route_All;

   --  Validation judges every control that tmp routed to it and moves
   --  the accepted ones to the folder their form and hour name.
   procedure Validate_All
     (Router : in out Dasyure_Sanitizer_Session.Session;
      Config : Dasyure_Server_Config.Server_Config)
   is
      Cycle  : Dasyure_Sanitizer_Session.Cycle_Status;
      Result : Dasyure_Spool_Validator.Validator_Result;
   begin
      for Pass in 1 .. 2000 loop
         Dasyure_Sanitizer_Session.Validate_One
           (Router, Config,
            Dasyure_Durable_Spool.V2.Current_Unix_Microseconds, Cycle, Result);
         exit when Cycle = Dasyure_Sanitizer_Session.Sanitizer_Idle;
      end loop;
   end Validate_All;

   --  Ready hands every due control to the lane or door its kind names.
   procedure Drain_Ready (Config : Dasyure_Server_Config.Server_Config) is
   begin
      for Pass in 1 .. 200 loop
         declare
            Users_Work  : constant Natural :=
              Dasyure_Queue.Process_Users
                (Config, Dasyure_Spool_Helpers.V2_Ready);
            Global_Work : constant Natural :=
              Dasyure_Queue.Process_Global
                (Config, Dasyure_Spool_Helpers.V2_Ready);
         begin
            exit when Users_Work = 0 and then Global_Work = 0;
         end;
      end loop;
   end Drain_Ready;

   function Live_Entries (Target : Delivery_Target) return Natural is
      Count  : Natural;
      Status : Live_Count_Status;
   begin
      Live_Count (Target, Count, Status);
      Check (Status = Live_Count_Read, "live count of the timeline");
      return Count;
   end Live_Entries;

   procedure Make_User (UID : String; Old_Entries : Positive) is
      User     : Dasyure_Storage.User;
      Password : Dasyure_Storage.Text;
      Path     : Unbounded_String;
      Data     : Dasyure_JSON.Value;
      F        : Ada.Text_IO.File_Type;
      Raw      : Unbounded_String;
   begin
      Check (Dasyure_Storage.Create_User (Config, UID, Password), "create " & UID);
      Check (Dasyure_Storage.Open_User (Config, UID, User), "open " & UID);
      Path := To_Unbounded_String
        (Ada.Directories.Compose (To_String (User.Basedir), "user.json"));
      Ada.Text_IO.Open (F, Ada.Text_IO.In_File, To_String (Path));
      while not Ada.Text_IO.End_Of_File (F) loop
         Append (Raw, Ada.Text_IO.Get_Line (F));
      end loop;
      Ada.Text_IO.Close (F);
      Data := Read (To_String (Raw));
      Set_Field (Data, "purge_days", Integer'(45));
      Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, To_String (Path));
      Ada.Text_IO.Put (F, Write (Data));
      Ada.Text_IO.Close (F);
      declare
         Home     : constant Delivery_Target := User_Target (User, Home_Timeline);
         Records  : Natural;
         Recovery : Journal_Recovery_Status;
      begin
         Recover_Journal (Home, Records, Recovery);
         for N in 1 .. Old_Entries loop
            Put (Home, "https://remote.example/" & UID & "/post/"
                 & Ada.Strings.Fixed.Trim (Positive'Image (N), Ada.Strings.Both),
                 50, 50, N);
         end loop;
      end;
   end Make_User;

   Base : constant String := Ada.Command_Line.Argument (1);
   Spool : constant String := Ada.Directories.Compose (Base, "spool");
   Alice_User, Bob_User : Dasyure_Storage.User;
   Alice_Home, Bob_Home : Delivery_Target;
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");
   Make_User ("alice", 40);
   Make_User ("bob", 1);
   Check (Dasyure_Storage.Open_User (Config, "alice", Alice_User), "open alice");
   Check (Dasyure_Storage.Open_User (Config, "bob", Bob_User), "open bob");
   Alice_Home := User_Target (Alice_User, Home_Timeline);
   Bob_Home := User_Target (Bob_User, Home_Timeline);
   Check (Live_Entries (Alice_Home) = 40, "alice starts with forty entries");
   Check (Live_Entries (Bob_Home) = 1, "bob starts with one entry");

   Check (Dasyure_Storage.Purge_All (Config), "purge completes");
   --  The purge is asynchronous: one retention action per timeline
   --  (four for each user and one for the federated timeline), no deletes
   --  yet.
   declare
      Actions : constant Natural :=
        Count_Json (Spool, """kind"":""local_action""");
      Deletes : constant Natural := Count_Json (Spool, """delete""");
   begin
      Check (Actions = 9, "nine retention actions wait:" & Natural'Image (Actions));
      Check (Deletes = 0, "the purge itself publishes no delete:"
             & Natural'Image (Deletes));
   end;

   declare
      Router : Dasyure_Sanitizer_Session.Session;
   begin
      Dasyure_Sanitizer_Session.Open
        (Router, Base, Dasyure_Spool_V2_Runtime.Generation);
      --  Tmp routes the actions, ready moves them to their local door
      --  without running them: no delete is published and no entry is
      --  touched.
      Route_All (Router, Config);
      Validate_All (Router, Config);
      Drain_Ready (Config);
      Check (Count_Json (Spool, """delete""") = 0,
             "dispatching the actions publishes no delete");
      Check (Live_Entries (Alice_Home) = 40
             and then Live_Entries (Bob_Home) = 1,
             "dispatching the actions keeps every entry");

      --  The local worker runs every action; they publish forty deletes
      --  for alice and one for bob into tmp, and no entry is gone yet.
      declare
         Users_Actions  : constant Natural :=
           Dasyure_Queue.Process_Users
             (Config, Dasyure_Spool_Helpers.V2_Local);
         Global_Actions : constant Natural :=
           Dasyure_Queue.Process_Global
             (Config, Dasyure_Spool_Helpers.V2_Local);
      begin
         Check (Users_Actions + Global_Actions > 0,
                "the local worker runs the actions");
      end;
      Check (Count_Json (Spool, """delete""") = 41,
             "the actions publish forty-one deletes:"
             & Natural'Image (Count_Json (Spool, """delete""")));
      Check (Live_Entries (Alice_Home) = 40
             and then Live_Entries (Bob_Home) = 1,
             "the deletes wait before taking any entry");

      --  Their hour is now: tmp routes all forty-one, ready hands them
      --  to the local door.
      Route_All (Router, Config);
      Validate_All (Router, Config);
      Drain_Ready (Config);

      --  One pass of the local worker takes a turn of at most sixteen
      --  claims from each Home: sixteen of alice's forty deletes and
      --  bob's only one leave twenty-four entries in alice's Home and
      --  none in bob's.  Alice's forty do not hold bob.
      declare
         Processed : constant Natural :=
           Dasyure_Queue.Process_Users
             (Config, Dasyure_Spool_Helpers.V2_Local);
      begin
         Check (Processed > 0,
                "one pass processes deletes:" & Natural'Image (Processed));
         Check (Live_Entries (Bob_Home) = 0,
                "one pass finishes bob's only entry");
         Check (Live_Entries (Alice_Home) = 24,
                "one pass takes a turn of alice's Home, not all of it:"
                & Natural'Image (Live_Entries (Alice_Home))
                & " processed" & Natural'Image (Processed));
      end;

      --  Later passes drain every timeline and the federated timeline.
      for Pass in 1 .. 200 loop
         declare
            Users_Work  : constant Natural :=
              Dasyure_Queue.Process_Users
                (Config, Dasyure_Spool_Helpers.V2_Local);
            Global_Work : constant Natural :=
              Dasyure_Queue.Process_Global
                (Config, Dasyure_Spool_Helpers.V2_Local);
         begin
            exit when Users_Work = 0 and then Global_Work = 0;
         end;
      end loop;
   end;
   Check (Live_Entries (Alice_Home) = 0, "alice's old entries are gone");
   Check (Live_Entries (Bob_Home) = 0, "bob's old entry is gone");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("spool turn selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Spool_Turn_Selftest;
