--  A purge row whose run ends incomplete waits before it is run again:
--  the queue's Fibonacci delay in minutes, counted from its last run,
--  never more than six hours, and a run that completes forgets it.
--
--  And what used to keep a row incomplete for ever: a post whose
--  attributedTo is an object or a list, or a post without a type, was
--  refused by the Delete the purge sends every time, stayed in the store
--  and was found again at every run.  Each is cleared at the first run.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;

with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Purge_Backoff;
with Stabbypossum_Queue;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Policy_Levels;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

procedure Stabbypossum_Purge_Retry_Selftest is
   package Rows renames Stabbypossum_Remote_Policy_Rows;
   package Backoff renames Stabbypossum_Purge_Backoff;
   use type Ada.Calendar.Time;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Root   : constant String := Ada.Command_Line.Argument (1);
   Config : Stabbypossum_Server_Config.Server_Config;
   T0     : constant Ada.Calendar.Time :=
     Ada.Calendar.Time_Of (2026, 11, 20, 3_600.0);

   function Minute (M : Natural) return Ada.Calendar.Time is
     (T0 + Duration (M) * 60.0);
begin
   --  The waits: 1, 1, 2, 3, 5, ... minutes, then six hours at most.
   declare
      Expected : constant array (1 .. 14) of Natural :=
        [60, 60, 120, 180, 300, 480, 780, 1_260, 2_040, 3_300, 5_340,
         8_640, 13_980, 21_600];
   begin
      for Count in Expected'Range loop
         Check (Backoff.Delay_After (Count) = Expected (Count),
                "wait after" & Count'Image & " incomplete runs");
      end loop;
      Check (Backoff.Delay_After (40) = Backoff.Max_Delay_Seconds,
             "the wait stops at six hours");
   end;

   --  A row that never completes, asked every minute for a day and a
   --  half: run at the Fibonacci minutes, never sooner.
   declare
      S        : Backoff.State;
      Key      : constant String := Backoff.Row_Key (False, "admin", "x");
      Expected : constant array (Positive range <>) of Natural :=
        [0, 1, 2, 4, 7, 12, 20, 33, 54, 88, 143, 232, 376, 609, 969,
         1_329, 1_689, 2_049];
      Runs     : Natural := 0;
      Last     : Natural := 0;
      Wait     : Natural;
   begin
      for M in 0 .. 2_100 loop
         if Backoff.Due (S, Key, Minute (M)) then
            Runs := Runs + 1;
            if Runs <= Expected'Last then
               Check (M = Expected (Runs),
                      "run" & Runs'Image & " at minute" & M'Image);
            end if;
            if Runs > 1 then
               Check ((M - Last) * 60
                        >= Backoff.Delay_After (Backoff.Failures (S, Key)),
                      "never sooner than the wait, minute" & M'Image);
            end if;
            Last := M;
            Backoff.Note_Incomplete (S, Key, Minute (M), Wait);
            Check (Wait = Backoff.Delay_After (Runs), "wait reported");
         end if;
      end loop;
      Check (Runs = Expected'Last, "runs in a day and a half:" & Runs'Image);
      Check (Backoff.Failures (S, Key) = Runs, "every run counted");

      --  It completes: forgotten, due at once.
      Backoff.Note_Complete (S, Key);
      Check (Backoff.Failures (S, Key) = 0, "a completed row is forgotten");
      Check (Backoff.Due (S, Key, Minute (2_101)), "and due at once");

      --  A row no longer pending is forgotten too.
      Backoff.Note_Incomplete (S, Key, Minute (0), Wait);
      declare
         function None (Name : String) return Boolean is (Name = "");
      begin
         Backoff.Retain (S, None'Access);
      end;
      Check (Backoff.Failures (S, Key) = 0, "a row gone is forgotten");
   end;

   --  Run_Purges itself.
   Config.Basedir := To_Unbounded_String (Root);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Admin_Account := To_Unbounded_String ("admin");
   declare
      Password : Stabbypossum_Storage.Text;
      Base     : constant String := Root & "/user/admin";
      Table    : constant String := Base & "/policy";
      S        : Backoff.State;

      function Actor (Name : String) return String is
        ("https://friendica.example/profile/" & Name);

      function Object_File (ID : String) return String is
        (Root & "/object/" & GNAT.MD5.Digest (ID) & ".json");

      procedure Store (ID, JSON : String) is
      begin
         Check (Stabbypossum_Storage.Overwrite_Object (Config, ID, Read (JSON)),
                "store " & ID);
      end Store;

      procedure Row (Target : String) is
         Item : Rows.Row;
      begin
         Item.Target := To_Unbounded_String (Target);
         Item.Level := Stabbypossum_Policy_Levels.None;   --  Purge goes with None only
         Item.Origin := To_Unbounded_String (Rows.Origin_Hand);
         Item.Purge := True;
         Check (Rows.Save (Base, Table, Item), "row " & Target);
      end Row;

      function Purged (Target : String) return Boolean is
         Item : Rows.Row;
      begin
         return Rows.Find (Base, Table, Target, Item) and then Item.Purged /= 0;
      end Purged;

      function Cleared (ID : String) return Boolean is
         Value : Stabbypossum_JSON.Value;
      begin
         return not Ada.Directories.Exists (Object_File (ID))
           or else (Stabbypossum_Storage.Get_Object (Config, ID, Value)
                    and then String_Field (Value, "type") = "Tombstone");
      end Cleared;

      function Post (Name : String) return String is
        ("https://friendica.example/objects/" & Name);

      Kinds : constant array (1 .. 4) of Unbounded_String :=
        [To_Unbounded_String ("plain"), To_Unbounded_String ("object"),
         To_Unbounded_String ("list"), To_Unbounded_String ("untyped")];
   begin
      Check (Stabbypossum_Storage.Create_User (Config, "admin", Password),
             "admin created");
      for Kind of Kinds loop
         declare
            Name : constant String := To_String (Kind);
            Who  : constant String := Actor (Name);
            Atto : constant String :=
              (if Name = "object"
               then "{""id"":""" & Who & """,""type"":""Person""}"
               elsif Name = "list"
               then "[{""id"":""" & Who & """,""type"":""Person""}]"
               else """" & Who & """");
         begin
            Store (Who, "{""id"":""" & Who & """,""type"":""Person""}");
            Store (Post (Name),
                   "{""id"":""" & Post (Name) & ""","
                   & (if Name = "untyped" then "" else """type"":""Note"",")
                   & """attributedTo"":" & Atto & ","
                   & """to"":[""https://www.w3.org/ns/activitystreams#Public""],"
                   & """content"":""hello"","
                   & """published"":""2026-11-01T10:00:00Z""}");
            Row (Who);
         end;
      end loop;

      --  One more whose run cannot complete: a file of the store that
      --  names it and cannot be read.
      Ada.Directories.Create_Path (Root & "/object");
      declare
         File : Ada.Text_IO.File_Type;
      begin
         Ada.Text_IO.Create
           (File, Ada.Text_IO.Out_File, Root & "/object/broken.json");
         Ada.Text_IO.Put (File, "{ " & Actor ("stuck") & " not json");
         Ada.Text_IO.Close (File);
      end;
      Row (Actor ("stuck"));

      Stabbypossum_Queue.Run_Purges
        (Config, Users => True, Backoff => S, Now => Minute (0));
      for Kind of Kinds loop
         Check (Cleared (Post (To_String (Kind))),
                To_String (Kind) & " post cleared at the first run");
         --  A post without a type cannot be made a tombstone, so its
         --  Delete is not applied and the run is not complete; the post
         --  is gone all the same, and the next run completes.
         if To_String (Kind) /= "untyped" then
            Check (Purged (Actor (To_String (Kind))),
                   To_String (Kind) & " row purged at the first run");
            Check (Backoff.Failures
                     (S, Backoff.Row_Key (False, "admin", Actor (To_String (Kind))))
                   = 0,
                   To_String (Kind) & " row not waiting");
         end if;
      end loop;

      declare
         Key : constant String :=
           Backoff.Row_Key (False, "admin", Actor ("stuck"));
      begin
         Check (not Purged (Actor ("stuck")), "the stuck row is not purged");
         Check (Backoff.Failures (S, Key) = 1, "one incomplete run");
         Stabbypossum_Queue.Run_Purges
           (Config, Users => True, Backoff => S, Now => Minute (0) + 30.0);
         Check (Backoff.Failures (S, Key) = 1, "not run again within its wait");
         Stabbypossum_Queue.Run_Purges
           (Config, Users => True, Backoff => S, Now => Minute (1));
         Check (Backoff.Failures (S, Key) = 2, "run again when due");

         Ada.Directories.Delete_File (Root & "/object/broken.json");
         Stabbypossum_Queue.Run_Purges
           (Config, Users => True, Backoff => S, Now => Minute (1) + 30.0);
         Check (Backoff.Failures (S, Key) = 2 and then not Purged (Actor ("stuck")),
                "not run again within its second wait");
         Stabbypossum_Queue.Run_Purges
           (Config, Users => True, Backoff => S, Now => Minute (2));
         Check (Purged (Actor ("stuck")), "the row completes when due");
         Check (Backoff.Failures (S, Key) = 0, "and is forgotten");
         Check (Purged (Actor ("untyped")),
                "the untyped post's row completes at its next run");
      end;
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("purge retry selftest ok");
   else
      Ada.Text_IO.Put_Line ("purge retry selftest:" & Failures'Image & " failures");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Purge_Retry_Selftest;
