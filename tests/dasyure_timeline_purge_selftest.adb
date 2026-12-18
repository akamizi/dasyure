--  The days a user keeps posts: an entry is taken out by the purge once
--  the earlier of its post's date and the moment it came into Home is
--  older than the user's purge_days.  Every entry stored counts, shown in
--  the timeline's pages or not: the pages are removed here, and the old
--  entries still go.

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
with Dasyure_Server_Config;
with Dasyure_Spool_Helpers;
with Dasyure_Spool_Validator;
with Dasyure_Spool_V2_Runtime;
with Dasyure_Storage;

procedure Dasyure_Timeline_Purge_Selftest is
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
   User   : Dasyure_Storage.User;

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
                  elsif Ada.Strings.Fixed.Index (Name, ".json") > 0 then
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
      Spool : constant String := Ada.Directories.Compose (Base, "spool");
   begin
      if Ada.Directories.Exists (Spool) then
         Walk (Spool);
      end if;
      return Count;
   end Count_Json;

   function Deletes_Published (Base : String) return Natural is
   begin
      return Count_Json (Base, """delete""");
   end Deletes_Published;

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

   Base : constant String := Ada.Command_Line.Argument (1);
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");
   declare
      Password : Dasyure_Storage.Text;
   begin
      Check (Dasyure_Storage.Create_User (Config, "alice", Password),
             "create alice");
   end;
   Check (Dasyure_Storage.Open_User (Config, "alice", User), "open alice");
   declare
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
      Data : Dasyure_JSON.Value;
      F    : Ada.Text_IO.File_Type;
      Raw  : Unbounded_String;
   begin
      Ada.Text_IO.Open (F, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (F) loop
         Append (Raw, Ada.Text_IO.Get_Line (F));
      end loop;
      Ada.Text_IO.Close (F);
      Data := Read (To_String (Raw));
      Set_Field (Data, "purge_days", Integer'(45));
      Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Put (F, Write (Data));
      Ada.Text_IO.Close (F);
   end;

   declare
      Home : constant Delivery_Target := User_Target (User, Home_Timeline);
      Records  : Natural;
      Recovery : Journal_Recovery_Status;
   begin
      Recover_Journal (Home, Records, Recovery);
      Put (Home, "https://remote.example/post/old", 50, 50, 1);
      Put (Home, "https://remote.example/post/fetched-late", 3, 60, 2);
      Put (Home, "https://remote.example/post/new", 3, 3, 3);
   end;
   --  The pages gone, the entries stay stored: what the purge must find.
   declare
      Pages : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "timeline-v1");
   begin
      if Ada.Directories.Exists (Pages) then
         Ada.Directories.Delete_Tree (Pages);
      end if;
   end;

   Check (Dasyure_Storage.Purge_All (Config), "purge completes");
   --  The purge only asks the local worker for a retention scan.
   Check (Count_Json (Base, """kind"":""local_action""") >= 1,
          "the purge queues a local retention action:"
          & Natural'Image
              (Count_Json (Base, """kind"":""local_action""")));
   --  The folders' threads in turn: tmp routes, ready hands the action to
   --  its local door, and the local worker runs it and the deletes it
   --  publishes.
   declare
      Router : Dasyure_Sanitizer_Session.Session;
   begin
      Dasyure_Sanitizer_Session.Open
        (Router, Base, Dasyure_Spool_V2_Runtime.Generation);
      for Pass in 1 .. 200 loop
         Route_All (Router, Config);
         Validate_All (Router, Config);
         Drain_Ready (Config);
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
   Check (Deletes_Published (Base) = 2,
          "the old entry and the old post are taken out, the new one kept:"
          & Natural'Image (Deletes_Published (Base)));
   declare
      Home  : constant Delivery_Target := User_Target (User, Home_Timeline);
      Count : Natural;
      Status : Live_Count_Status;
   begin
      Live_Count (Home, Count, Status);
      Check (Status = Live_Count_Read and then Count = 1,
             "only the new entry remains live:"
             & Natural'Image (Count));
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("timeline purge selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Timeline_Purge_Selftest;
