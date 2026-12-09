with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_HTTP_Service;
with Stabbypossum_HTTP_In_Helpers;

with GNAT.MD5;
with GNAT.OS_Lib;
with Stabbypossum_JSON;

with Stabbypossum_Account_Import_Helpers;
with Stabbypossum_Account_Lists;
with Stabbypossum_Content_Type_Helpers;
with Stabbypossum_CLI_Spool_Boundary;
with Stabbypossum_Dead_Instances;
with Stabbypossum_Memory_Samples;
with Stabbypossum_Stats;
with Stabbypossum_Stats_Report;
with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Emoji_Content;
with Stabbypossum_Federated_View;
with Stabbypossum_Feeds;
with Stabbypossum_FS;
with Stabbypossum_Local_Delivery;
with Stabbypossum_HTTP;
with Stabbypossum_Host_Resources;
with Stabbypossum_Protocol_Health;
with Stabbypossum_Log;
with Stabbypossum_Misc_Format_Helpers;
with Stabbypossum_Number_Format_Helpers;
with Stabbypossum_Instance_Auto_Block;
with Stabbypossum_Remote_Policy_Convert;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Account_Expiry;
with Stabbypossum_Remote_Policy_Follows;
with Stabbypossum_Sweep_Schedule;
with Stabbypossum_Account_Tarpit;
with Stabbypossum_Followers_Sync;
with Stabbypossum_Graph_Repair;
with Stabbypossum_Blog_Retirement;
with Stabbypossum_Group_Refresh;
with Stabbypossum_Thread_Backfill;
with Stabbypossum_Timeline_Consistency;
with Stabbypossum_Purge_Backoff;
with Stabbypossum_Queue;
with Stabbypossum_Queue_Worker_Helpers;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Maintenance;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Selftest;
with Stabbypossum_Spool_Sanitizer;
with Stabbypossum_Spool_Validator;
with Stabbypossum_Spool_V2_Activation;
with Stabbypossum_Spool_Wakeup;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_Spool_Retention;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_IO.V2;
with Stabbypossum_Spool_Gauges;
with Stabbypossum_Spool_Journal;
with Stabbypossum_Spool_Queues;
with Stabbypossum_Spool_Watchdog;
with Stabbypossum_Fault_Hang;
with Stabbypossum_Instance_Reputation;
with Stabbypossum_Storage;
with Stabbypossum_URL_Helpers;
with Stabbypossum_Version;


procedure Stabbypossum is
   use type Ada.Calendar.Time;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_S2S_HTTP.Signature_Verification_Result;

   Server : Stabbypossum_HTTP_Service.Service;

   function Port_Argument return Natural is
   begin
      if Ada.Command_Line.Argument_Count >= 2 then
         return Natural'Value (Ada.Command_Line.Argument (2));
      end if;

      return 8008;
   exception
      when Constraint_Error =>
         Ada.Text_IO.Put_Line ("stabbypossum: invalid port");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return 0;
   end Port_Argument;

   function Basedir_Argument return String is
   begin
      if Ada.Command_Line.Argument_Count >= 3 then
         return Ada.Command_Line.Argument (3);
      elsif Ada.Environment_Variables.Exists ("STABBYPOSSUM_BASEDIR") then
         return Ada.Environment_Variables.Value ("STABBYPOSSUM_BASEDIR");
      elsif Ada.Environment_Variables.Exists ("SNAC_BASEDIR") then
         return Ada.Environment_Variables.Value ("SNAC_BASEDIR");
      else
         return ".";
      end if;
   end Basedir_Argument;

   function Uses_SNAC_Basedir return Boolean is
   begin
      return Ada.Environment_Variables.Exists ("SNAC_BASEDIR");
   end Uses_SNAC_Basedir;

   function Command_Basedir return String is
   begin
      if Uses_SNAC_Basedir then
         return Ada.Environment_Variables.Value ("SNAC_BASEDIR");
      elsif Ada.Command_Line.Argument_Count >= 2 then
         return Ada.Command_Line.Argument (2);
      else
         return "";
      end if;
   end Command_Basedir;

   function Command_Arg_Count return Natural is
      Count : constant Natural := Ada.Command_Line.Argument_Count;
   begin
      if Uses_SNAC_Basedir then
         if Count <= 1 then
            return 0;
         end if;

         return Count - 1;
      else
         if Count <= 2 then
            return 0;
         end if;

         return Count - 2;
      end if;
   end Command_Arg_Count;

   function Command_Arg (Index : Positive) return String is
      Position : constant Positive :=
        (if Uses_SNAC_Basedir then Index + 1 else Index + 2);
   begin
      return Ada.Command_Line.Argument (Position);
   end Command_Arg;

   function Image (Value : Natural) return String is
   begin
      return Ada.Strings.Fixed.Trim
        (Natural'Image (Value), Ada.Strings.Left);
   end Image;

   function Read_File (Path : String) return String is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Stabbypossum_FS.Read_Text_File_Under (Root, Path);
   end Read_File;

   function Write_Text_File (Path, Value : String) return Boolean is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Stabbypossum_FS.Write_Exact_Text_File_Under
        (Root, Path, Value, Overwrite => True);
   end Write_Text_File;

   function Read_Text_Lines
     (Path : String) return Ada.Strings.Unbounded.Unbounded_String
   is
      Result : Ada.Strings.Unbounded.Unbounded_String;
      Text   : constant String := Read_File (Path);
      First  : Natural := Text'First;
   begin
      while Text /= "" and then First <= Text'Last loop
         declare
            Stop : constant Natural :=
              Ada.Strings.Fixed.Index
                (Source  => Text,
                 Pattern => String'(1 => ASCII.LF),
                 From    => First);
            Last : constant Natural :=
              (if Stop = 0 then Text'Last else Stop - 1);
         begin
            if Last >= First then
               Ada.Strings.Unbounded.Append
                 (Result,
                  Ada.Strings.Fixed.Trim
                    (Text (First .. Last), Ada.Strings.Both));
            end if;
            Ada.Strings.Unbounded.Append (Result, ASCII.LF);

            exit when Stop = 0;
            First := Stop + 1;
         end;
      end loop;

      return Result;
   exception
      when others =>
         return Ada.Strings.Unbounded.Null_Unbounded_String;
   end Read_Text_Lines;

   function Unix_Now return Natural is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      Elapsed : constant Duration := Ada.Calendar.Clock - Epoch;
      Whole : constant Long_Long_Integer := Long_Long_Integer (Elapsed);
   begin
      if Whole < 0 then
         return 0;
      end if;

      return Natural (Whole);
   end Unix_Now;

   function Uptime_Image (Seconds : Natural) return String is
   begin
      return Stabbypossum_Number_Format_Helpers.Uptime_Image (Seconds);
   end Uptime_Image;

   function ISO_UTC_At (Date : Ada.Calendar.Time) return String is
      Image : constant String :=
        Ada.Calendar.Formatting.Image
          (Date                  => Date,
           Include_Time_Fraction => False,
           Time_Zone             => 0);
   begin
      return Image (Image'First .. Image'First + 9)
        & "T"
        & Image (Image'First + 11 .. Image'Last)
        & "Z";
   end ISO_UTC_At;

   function Scheduled_Date (Value : String) return String is
      Year   : Ada.Calendar.Year_Number;
      Month  : Ada.Calendar.Month_Number;
      Day    : Ada.Calendar.Day_Number;
      Hour   : Natural;
      Minute : Natural;
      Second : Natural;
   begin
      if Value'Length /= 14 then
         return "";
      end if;

      Year := Ada.Calendar.Year_Number'Value
        (Value (Value'First .. Value'First + 3));
      Month := Ada.Calendar.Month_Number'Value
        (Value (Value'First + 4 .. Value'First + 5));
      Day := Ada.Calendar.Day_Number'Value
        (Value (Value'First + 6 .. Value'First + 7));
      Hour := Natural'Value
        (Value (Value'First + 8 .. Value'First + 9));
      Minute := Natural'Value
        (Value (Value'First + 10 .. Value'First + 11));
      Second := Natural'Value
        (Value (Value'First + 12 .. Value'First + 13));

      if Hour > 23 or else Minute > 59 or else Second > 59 then
         return "";
      end if;

      return ISO_UTC_At
        (Ada.Calendar.Time_Of
           (Year,
            Month,
            Day,
            Ada.Calendar.Day_Duration (Hour) * 3600.0
            + Ada.Calendar.Day_Duration (Minute) * 60.0
            + Ada.Calendar.Day_Duration (Second)));
   exception
      when others =>
         return "";
   end Scheduled_Date;

   function Read_Stdin return String is
      Data : Ada.Strings.Unbounded.Unbounded_String;
   begin
      while not Ada.Text_IO.End_Of_File loop
         Ada.Strings.Unbounded.Append (Data, Ada.Text_IO.Get_Line);
         Ada.Strings.Unbounded.Append (Data, ASCII.LF);
      end loop;

      return Ada.Strings.Unbounded.To_String (Data);
   end Read_Stdin;

   function Read_Prompt
     (Prompt  : String;
      Default : String := "") return String
   is
      Line : Ada.Strings.Unbounded.Unbounded_String;
   begin
      Ada.Text_IO.Put (Prompt);

      if Default /= "" then
         Ada.Text_IO.Put (" [" & Default & "]");
      end if;

      Ada.Text_IO.Put (": ");
      Ada.Text_IO.Flush;

      Line := Ada.Strings.Unbounded.To_Unbounded_String
        (Ada.Strings.Fixed.Trim
           (Ada.Text_IO.Get_Line, Ada.Strings.Both));

      if Ada.Strings.Unbounded.To_String (Line) = "" then
         return Default;
      end if;

      return Ada.Strings.Unbounded.To_String (Line);
   exception
      when Ada.Text_IO.End_Error =>
         return Default;
   end Read_Prompt;

   function Parse_Natural_Default
     (Value   : String;
      Default : Natural) return Natural
   is
   begin
      if Value = "" then
         return Default;
      end if;

      return Natural'Value (Value);
   exception
      when others =>
         return 0;
   end Parse_Natural_Default;

   procedure Bootstrap_Admin
     (Config : Stabbypossum_Server_Config.Server_Config)
   is
      Has_UID : constant Boolean :=
        Ada.Environment_Variables.Exists ("ADMIN_USER");
      Has_Password : constant Boolean :=
        Ada.Environment_Variables.Exists ("ADMIN_PASSWORD");
   begin
      if not Has_UID and then not Has_Password then
         return;
      end if;

      --  A misconfigured admin bootstrap must not stop the server: say so
      --  and carry on without creating the account.
      if not Has_UID or else not Has_Password then
         Stabbypossum_Log.Error_XULF
              (Context => "app.bootstrap",
               Event   => "admin-not-created",
               Reason  => "admin-user-and-password-must-be-set-together",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Site    => "xulf-d4073038-05e7-455a-bf47-15192fd13594",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "bootstrap-admin")
                 & Stabbypossum_Log.Field ("retry", "fix-configuration"),
               Required_Fields => "action,retry");
            return;
      end if;

      declare
         UID      : constant String :=
           Ada.Environment_Variables.Value ("ADMIN_USER");
         Password : constant String :=
           Ada.Environment_Variables.Value ("ADMIN_PASSWORD");
         Existing : Stabbypossum_Storage.User;
      begin
         if UID = "" or else Password = "" then
            Stabbypossum_Log.Error_XULF
              (Context => "app.bootstrap",
               Event   => "admin-not-created",
               Reason  => "admin-user-and-password-must-not-be-empty",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Site    => "xulf-d4073038-05e7-455a-bf47-15192fd13594",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "bootstrap-admin")
                 & Stabbypossum_Log.Field ("retry", "fix-configuration"),
               Required_Fields => "action,retry");
            return;
         end if;

         if Stabbypossum_Storage.Open_User (Config, UID, Existing) then
            Stabbypossum_Log.Info_XULF
              (Context => "app.bootstrap",
               Event   => "admin-exists",
               Reason  => "admin-user-already-present",
               File    => "src/app/stabbypossum.adb",
               Line    => 328,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("action", "bootstrap-admin")
                 & Stabbypossum_Log.Field ("retry", "false"));
            return;
         end if;

         if not Stabbypossum_Storage.Create_User_With_Password
           (Config, UID, Password)
         then
            Stabbypossum_Log.Error_XULF
              (Context => "app.bootstrap",
               Event   => "admin-not-created",
               Reason  => "admin-user-not-creatable",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Site    => "xulf-d4073038-05e7-455a-bf47-15192fd13594",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("action", "bootstrap-admin")
                 & Stabbypossum_Log.Field ("retry", "fix-configuration"),
               Required_Fields => "action,retry");
            return;
         end if;

         Stabbypossum_Log.Info_XULF
           (Context => "app.bootstrap",
            Event   => "admin-created",
            Reason  => "admin-user-created",
            File    => "src/app/stabbypossum.adb",
            Line    => 345,
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("action", "bootstrap-admin")
              & Stabbypossum_Log.Field ("retry", "false"));
      end;
   end Bootstrap_Admin;

   procedure Run_Queue_Loop
     (Config : Stabbypossum_Server_Config.Server_Config)
   is
      --  The next midnight, system time: Ada.Calendar's Split and Time_Of
      --  are in it.  Tomorrow's date, so a day of 23 or 25 hours is right.
      function Next_Midnight return Ada.Calendar.Time is
         Year    : Ada.Calendar.Year_Number;
         Month   : Ada.Calendar.Month_Number;
         Day     : Ada.Calendar.Day_Number;
         Seconds : Ada.Calendar.Day_Duration;
      begin
         Ada.Calendar.Split
           (Ada.Calendar.Clock + 86_400.0, Year, Month, Day, Seconds);
         return Ada.Calendar.Time_Of (Year, Month, Day, 0.0);
      end Next_Midnight;

      --  Rows with Purge still to do are looked for every minute in the
      --  instance's table and the admin's, every user's at midnight.
      Next_Row_Purge : Ada.Calendar.Time := Ada.Calendar.Clock;
      Next_User_Purge : Ada.Calendar.Time := Next_Midnight;
      --  The federated timeline back to its newest 256, once an hour.
      Next_Federated_Trim : Ada.Calendar.Time := Ada.Calendar.Clock + 300.0;
      --  When a row whose purge ended incomplete is run again: this
      --  loop's alone, and empty after a restart.
      Purge_Backoff : Stabbypossum_Purge_Backoff.State;
      --  The shared inboxes earlier releases collected from every actor
      --  they fetched, in basedir/inbox, one file each, to send each
      --  public post to all of them.  Nothing reads or writes them now:
      --  the folder is removed once, here, and again an hour later if
      --  that failed.
      Next_Inbox_Removal : Ada.Calendar.Time := Ada.Calendar.Clock;
      Inboxes_Removed : Boolean := False;

      procedure Remove_Collected_Inboxes is
         Folder : constant String := Ada.Directories.Compose
           (Ada.Strings.Unbounded.To_String (Config.Basedir), "inbox");
         Count  : Natural := 0;
         procedure One (Name : String) is
            pragma Unreferenced (Name);
         begin
            Count := Count + 1;
         end One;
      begin
         if not Stabbypossum_FS.Exists (Folder) then
            Inboxes_Removed := True;
            return;
         end if;
         if not Stabbypossum_FS.Scan_Names_Under (Folder, One'Access) then
            raise Program_Error with "inbox folder listing incomplete";
         end if;
         Stabbypossum_FS.Delete_Tree (Folder);
         Inboxes_Removed := True;
         Stabbypossum_Log.Info_XULF
           (Context => "app.queue-loop",
            Event   => "collected-inboxes-removed",
            Reason  => "inbox-collection-retired",
            File    => "src/app/stabbypossum.adb",
            Line    => 1,
            Site    => "xulf-8d2f6a19-4b7e-4c30-9e15-a6c3b07d5f42",
            Extra   =>
              Stabbypossum_Log.Field ("folder", Folder)
              & Stabbypossum_Log.Field ("files", Count)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "folder,files,retry");
      exception
         when Error : others =>
            Next_Inbox_Removal := Ada.Calendar.Clock + 3600.0;
            Stabbypossum_Log.Error_XULF
              (Context => "app.queue-loop",
               Event   => "collected-inboxes-not-removed",
               Reason  => "inbox-collection-retired",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("folder", Folder)
                 & Stabbypossum_Log.Field ("files-listed", Count)
                 & Stabbypossum_Log.Field
                     ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Stabbypossum_Log.Field
                     ("message", Ada.Exceptions.Exception_Message (Error))
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "folder,files-listed,exception,retry");
      end Remove_Collected_Inboxes;
      --  The start-up sweep moved what an earlier release left in the
      --  old egress and deferred folders into the lanes; one whose move
      --  failed is tried again here, every hour, rather than left until
      --  the next start.
      Next_Lane_Sweep : Ada.Calendar.Time := Ada.Calendar.Clock + 3600.0;
      Next_Purge : Ada.Calendar.Time :=
        Ada.Calendar.Clock + 10.0 * 60.0;
      Next_RSS : Ada.Calendar.Time :=
        --  A restart must not postpone feed imports for fifteen minutes.
        --  The first ordinary scheduler pass happens shortly after startup;
        --  subsequent passes retain the configured multi-hour cadence.
        Ada.Calendar.Clock + 5.0;
      Cycle : Natural := 0;

      --  One thread, one folder; one folder, one thread.  These three
      --  read the folders where work happens, each its own, across the
      --  global partition and every user's.  They replace one thread
      --  that read all six and a second that read the same six again.
      task Ready_Worker is
         entry Start;
      end Ready_Worker;

      --  The door to other servers is eight lanes, egress-0 ..
      --  egress-7, and each has its own thread: Egress_Workers (k)
      --  reads egress-k and nothing else.
      task type Egress_Worker is
         entry Start (Lane : Stabbypossum_Spool_Helpers.V2_Lane);
      end Egress_Worker;

      Egress_Workers : array (Stabbypossum_Spool_Helpers.V2_Lane)
        of Egress_Worker;

      task Local_Worker is
         entry Start;
      end Local_Worker;

      --  Moves each timeline from the earlier store into its Maildir, one
      --  at a time, the newest posts first; doc/timeline-maildir.md.
      task Migration_Worker is
         entry Start;
      end Migration_Worker;

      procedure Run_Work_Folder
        (Folder  : Stabbypossum_Spool_Helpers.V2_Worker_Folder;
         Context : String)
      is
         Cycle : Natural := 0;
      begin
         Stabbypossum_Log.Info_XULF
           (Context => Context,
            Event   => "started",
            Reason  => "folder-worker-enabled",
            File    => "src/app/stabbypossum.adb",
            Line    => 1,
            Site    => "xulf-6b9d3f21-47ae-4c08-95d1-3e70a2c84f56",
            Extra   =>
              Stabbypossum_Log.Field
                ("basedir", Ada.Strings.Unbounded.To_String (Config.Basedir))
              & Stabbypossum_Log.Field
                ("folder",
                 Stabbypossum_Spool_Helpers.V2_State_Directory_Name (Folder))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "basedir,folder,retry");

         loop
            --  The handler is inside the cycle.  A folder whose thread
            --  has ended is never read again, and a payload in it never
            --  reaches a final state.
            begin
               declare
                  Count : constant Natural :=
                    Stabbypossum_Queue.Process_Global (Config, Folder)
                    + Stabbypossum_Queue.Process_Users (Config, Folder);
                  Decision : constant
                    Stabbypossum_Queue_Worker_Helpers.Worker_Cycle_Decision :=
                      Stabbypossum_Queue_Worker_Helpers.Decide_Cycle (Count);
               begin
                  Cycle := Cycle + 1;
                  if Count > 0 then
                     Stabbypossum_Spool_Gauges.Advance
                       (Stabbypossum_Spool_Gauges.Of_State (Folder));
                  end if;
                  Stabbypossum_Spool_Gauges.Doing
                    (Stabbypossum_Spool_Gauges.Of_State (Folder),
                     Stabbypossum_Spool_Gauges.Op_Waiting_For_Work);
                  Stabbypossum_Log.Debug_XULF
                    (Context => Context,
                     Event   => "cycle",
                     Reason  =>
                       (if Stabbypossum_Queue_Worker_Helpers.Should_Sleep
                              (Decision)
                        then "idle"
                        else "work-processed"),
                     File    => "src/app/stabbypossum.adb",
                     Line    => 1,
                     Site    => "xulf-0f4a8d52-7c31-4e69-b2a0-95d16e3c7018",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("action",
                          Stabbypossum_Spool_Helpers.V2_State_Directory_Name
                            (Folder))
                       & Stabbypossum_Log.Field
                         ("basedir",
                          Ada.Strings.Unbounded.To_String (Config.Basedir))
                       & Stabbypossum_Log.Field ("cycle", Integer (Cycle))
                       & Stabbypossum_Log.Field
                         ("processed-count", Integer (Count))
                       & Stabbypossum_Log.Field
                         ("sleep-seconds",
                          (if Stabbypossum_Queue_Worker_Helpers.Should_Sleep
                                (Decision)
                           then Integer (Stabbypossum_Spool_Wakeup.Rescan)
                           else 0))
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,basedir,cycle,processed-count,"
                       & "sleep-seconds,retry");

                  --  Nothing to do: wait to be woken by the step that
                  --  puts a file in this folder.
                  if Stabbypossum_Queue_Worker_Helpers.Should_Sleep (Decision)
                  then
                     Stabbypossum_Spool_Wakeup.Wait
                       (Folder, Stabbypossum_Spool_Wakeup.Rescan);
                  end if;
               end;
            exception
               when Error : others =>
                  Stabbypossum_Log.Error_XULF
                    (Context => Context,
                     Event   => "cycle-failed",
                     Reason  => "exception",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 1,
                     Site    => "xulf-8c25b7e3-19df-4a06-83b5-21e74f0d9a6c",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("action",
                          Stabbypossum_Spool_Helpers.V2_State_Directory_Name
                            (Folder))
                       & Stabbypossum_Log.Field
                         ("exception",
                          Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields => "action,exception,retry");
                  delay 1.0;
            end;
         end loop;
      end Run_Work_Folder;

      --  A memory state's thread: it first takes into its queue what an
      --  earlier release left in its folders, a batch at a time between
      --  batches of work, then waits on its queue and nothing else.
      procedure Run_Memory_Folder
        (Folder  : Stabbypossum_Spool_Helpers.V2_Worker_Folder;
         Context : String)
      is
         package Gauges renames Stabbypossum_Spool_Gauges;
         Which : constant Gauges.Gauge := Gauges.Of_State (Folder);
         Is_Lane : constant Boolean :=
           Folder in Stabbypossum_Spool_Helpers.V2_Egress_State;
         Lane : constant Stabbypossum_Spool_Helpers.V2_Lane :=
           Stabbypossum_Spool_Helpers.V2_Lane_Of (Folder);
         Memory : constant Stabbypossum_Spool_Queues.Memory_State :=
           (if Folder in Stabbypossum_Spool_Helpers.V2_Ready
            then Stabbypossum_Spool_Queues.Ready
            elsif Is_Lane
            then Stabbypossum_Spool_Queues.Memory_State'Val
              (Stabbypossum_Spool_Queues.Memory_State'Pos
                 (Stabbypossum_Spool_Queues.Egress_0) + Natural (Lane))
            else Stabbypossum_Spool_Queues.Local);
         Legacy : Stabbypossum_Spool_IO.V2.Legacy_Cursor;
         Drained : Boolean := False;
         --  A lane seen at its limit wakes its room once it is down to
         --  half: this worker's own variable (doc/spool-memory.md).
         Was_Full : Boolean := False;
         Moved : Natural;
         Count : Natural;
      begin
         Stabbypossum_Log.Info_XULF
           (Context => Context,
            Event   => "started",
            Reason  => "memory-worker-enabled",
            File    => "src/app/stabbypossum.adb",
            Line    => 1,
            Site    => "xulf-3a7c1e58-2d9b-4f06-a4e1-8b5d0c7f2e93",
            Extra   =>
              Stabbypossum_Log.Field
                ("folder",
                 Stabbypossum_Spool_Helpers.V2_State_Directory_Name (Folder))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "folder,retry");
         loop
            begin
               if not Drained then
                  Stabbypossum_Spool_IO.V2.Drain_Legacy
                    (Legacy, Folder, 64, Moved, Drained);
               end if;
               for Turn in 1 .. 64 loop
                  Gauges.Set_Backlog
                    (Which, Stabbypossum_Spool_Queues.Places (Memory));
                  Gauges.Doing (Which, Gauges.Op_Waiting_For_Work);
                  Count := Stabbypossum_Queue.Process_Memory
                    (Config, Folder,
                     Wait => (if Drained then 60.0 else 0.0));
                  if Is_Lane then
                     Stabbypossum_Spool_IO.V2.Note_Lane_Turn (Lane, Was_Full);
                  end if;
                  exit when Count = 0;
                  Gauges.Advance (Which);
               end loop;
            exception
               when Error : others =>
                  Gauges.Doing (Which, Gauges.Op_Retrying_After_Error);
                  Stabbypossum_Log.Error_XULF
                    (Context => Context,
                     Event   => "cycle-failed",
                     Reason  => "exception",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 1,
                     Site    => "xulf-9e4b2d71-6c0a-4f38-b5e2-1d7f3a8c6b04",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("exception", Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields => "exception,retry");
                  delay 1.0;
            end;
         end loop;
      end Run_Memory_Folder;

      task body Ready_Worker is
      begin
         accept Start;
         --  Started only once the memory states are (Spool_Starter).
         Run_Memory_Folder (Stabbypossum_Spool_Helpers.V2_Ready, "spool.ready");
      end Ready_Worker;

      task body Egress_Worker is
         Folder : Stabbypossum_Spool_Helpers.V2_Egress_State :=
           Stabbypossum_Spool_Helpers.V2_Egress_0;
      begin
         accept Start (Lane : Stabbypossum_Spool_Helpers.V2_Lane) do
            Folder := Stabbypossum_Spool_Helpers.V2_Egress_Of (Lane);
         end Start;
         --  Started only once the memory states are (Spool_Starter): a
         --  lane is a queue in memory.
         Run_Memory_Folder
           (Folder,
            "spool." & Stabbypossum_Spool_Helpers.V2_State_Directory_Name
                         (Folder));
      end Egress_Worker;

      task body Local_Worker is
      begin
         accept Start;
         --  Started only once the memory states are (Spool_Starter).
         Run_Memory_Folder (Stabbypossum_Spool_Helpers.V2_Local, "spool.local");
      end Local_Worker;

      task body Migration_Worker is
         User_Root : constant String :=
           Ada.Directories.Compose
             (Ada.Strings.Unbounded.To_String (Config.Basedir), "user");
         Pending : Boolean := True;

         procedure Migrate (Target : Stabbypossum_Local_Delivery.Delivery_Target) is
            Copies   : Natural;
            Complete : Boolean;
         begin
            Stabbypossum_Local_Delivery.Migrate (Target, Copies, Complete);
            Pending := Pending or else not Complete;
         end Migrate;

         procedure Migrate_User (Path : String) is
            User : Stabbypossum_Storage.User;
         begin
            if Stabbypossum_Storage.Open_User
              (Config, Ada.Directories.Simple_Name (Path), User)
            then
               Migrate (Stabbypossum_Local_Delivery.User_Target
                          (User, Stabbypossum_Local_Delivery.Home_Timeline));
               Migrate (Stabbypossum_Local_Delivery.User_Target
                          (User, Stabbypossum_Local_Delivery.Notifications_Timeline));
               Migrate (Stabbypossum_Local_Delivery.User_Target
                          (User, Stabbypossum_Local_Delivery.Groups_Timeline));
               Migrate (Stabbypossum_Local_Delivery.User_Target
                          (User, Stabbypossum_Local_Delivery.Authored_Timeline));
            end if;
         end Migrate_User;
      begin
         accept Start;
         while Pending loop
            begin
               Pending := False;
               Migrate (Stabbypossum_Local_Delivery.Federated_Target (Config));
               if not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
                 (User_Root, Migrate_User'Access)
               then
                  Pending := True;
               end if;
            exception
               when Error : others =>
                  Pending := True;
                  Stabbypossum_Log.Error_XULF
                    (Context => "local.delivery.migration",
                     Event   => "pass-failed",
                     Reason  => "exception",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 1,
                     Site    => "xulf-c2f84a6e-9d13-4b57-8e0a-5f3b7d1c9a24",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("exception", Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields => "exception,retry");
            end;
            if Pending then
               delay 60.0;
            end if;
         end loop;
      end Migration_Worker;


   begin
      Stabbypossum_Log.Initialize (Config.Debug);
      Stabbypossum_Log.Info_XULF
        (Context => "app.queue-loop",
         Event   => "started",
         Reason  => "queue-loop-enabled",
         File    => "src/app/stabbypossum.adb",
         Line    => 427,
         Extra   =>
           Stabbypossum_Log.Field
             ("basedir", Ada.Strings.Unbounded.To_String (Config.Basedir))
           & Stabbypossum_Log.Field ("retry", "false"));

      if not Stabbypossum_Storage.Enqueue_Fsck (Config) then
         Stabbypossum_Log.Error_XULF
           (Context => "app.queue-loop",
            Event   => "enqueue-failed",
            Reason  => "fsck-enqueue-failed",
            File    => "src/app/stabbypossum.adb",
            Line    => 439,
            Extra   =>
              Stabbypossum_Log.Field ("action", "enqueue-fsck")
              & Stabbypossum_Log.Field
                ("basedir", Ada.Strings.Unbounded.To_String (Config.Basedir))
              & Stabbypossum_Log.Field ("retry", "true"));
      end if;

      Migration_Worker.Start;
      Ready_Worker.Start;
      for Lane in Stabbypossum_Spool_Helpers.V2_Lane loop
         Egress_Workers (Lane).Start (Lane);
      end loop;
      Local_Worker.Start;

      loop
         begin
            declare
               Swept_Blocks : Natural := 0;
               --  Folder work belongs to the folder threads now.  What
               --  is left here is maintenance that is not a folder: the
               --  nightly sweeps and the feed poll.
               Count : constant Natural := 0;
               Decision : constant
                 Stabbypossum_Queue_Worker_Helpers.Worker_Cycle_Decision :=
                   Stabbypossum_Queue_Worker_Helpers.Decide_Cycle (Count);
            begin
               Cycle := Cycle + 1;

               if not Inboxes_Removed
                 and then Ada.Calendar.Clock >= Next_Inbox_Removal
               then
                  Remove_Collected_Inboxes;
               end if;

               --  FEP-8fcf headers noted at the inbox.
               Stabbypossum_Followers_Sync.Run (Config);

               --  Asked of the disk, not of a counter that a restart
               --  would reset: a server redeployed every few minutes
               --  would otherwise never reach a daily sweep, and never
               --  readmit anybody.
               if Stabbypossum_Sweep_Schedule.Is_Due
                 (Stabbypossum_Storage.Seconds_Since_Instance_Sweep
                    (Ada.Strings.Unbounded.To_String (Config.Basedir),
                     Stabbypossum_Instance_Auto_Block.Blocked_Automatically),
                  Stabbypossum_Sweep_Schedule.Daily)
               then
                  Swept_Blocks :=
                    Stabbypossum_Queue.Reconcile_Automatic_Blocks (Config);
               end if;

               --  What the timelines show has to open: every six hours
               --  what is missing is asked for again, and what stays
               --  broken is removed.  The marker goes first, so a run
               --  that dies half way is not retried in a loop.
               if Stabbypossum_Sweep_Schedule.Is_Due
                 (Stabbypossum_Timeline_Consistency.Seconds_Since_Run
                    (Ada.Strings.Unbounded.To_String (Config.Basedir)),
                  Stabbypossum_Timeline_Consistency.Every)
               then
                  Stabbypossum_Timeline_Consistency.Note_Run
                    (Ada.Strings.Unbounded.To_String (Config.Basedir));
                  Stabbypossum_Timeline_Consistency.Run (Config);
                  --  An account that left a follow of ours unanswered for
                  --  three days is held back for three days.
                  Stabbypossum_Account_Tarpit.Run (Config);
            Stabbypossum_Graph_Repair.Run (Config);
                  --  A moved account is deleted after its days, and leaves
                  --  its tombstone (FEP-7628).
                  Stabbypossum_Queue.Retire_Moved_Accounts (Config);
                  --  The marks of threads read more than six hours ago.
                  Stabbypossum_Thread_Backfill.Sweep (Config);
               end if;

               --  A row with a maximum of 0 leaves no follow standing:
               --  once a night, whatever is left under one is removed.
               if Stabbypossum_Sweep_Schedule.Is_Due
                 (Stabbypossum_Remote_Policy_Follows.Seconds_Since_Run
                    (Ada.Strings.Unbounded.To_String (Config.Basedir)),
                  Stabbypossum_Remote_Policy_Follows.Every)
               then
                  Stabbypossum_Remote_Policy_Follows.Note_Run
                    (Ada.Strings.Unbounded.To_String (Config.Basedir));
                  --  What the startup could not convert is tried again.
                  Stabbypossum_Remote_Policy_Convert.Run (Config);
                  Stabbypossum_Remote_Policy_Follows.Run (Config);
               end if;

               --  Accounts left inactive, or without a profile, past the
               --  administrator's days: each rule once a day.
               Stabbypossum_Account_Expiry.Run (Config);

               --  Said from the loop as well as from the sweep, because
               --  this is the only exit an automatic block has: if it
               --  ever stops running, nobody is ever readmitted, and
               --  that has to be visible from where the cycle is
               --  watched rather than only from inside the sweep.
               if Swept_Blocks > 0 then
                  Stabbypossum_Log.Debug_XULF
                    (Context => "app.queue-loop",
                     Event   => "instance-policy-sweep",
                     Reason  => "probes-enqueued",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 1,
                     Site    => "xulf-3c9d7b21-8e64-4a05-b1f7-2d6a9e04c8b5",
                     Extra   =>
                       Stabbypossum_Log.Field ("automatic", Swept_Blocks),
                     Required_Fields => "automatic");
               end if;

               if Ada.Calendar.Clock >= Next_Row_Purge then
                  Next_Row_Purge := Ada.Calendar.Clock + 60.0;
                  Stabbypossum_Queue.Run_Purges
                    (Config, Users => Ada.Calendar.Clock >= Next_User_Purge,
                     Backoff => Purge_Backoff);
                  if Ada.Calendar.Clock >= Next_User_Purge then
                     Next_User_Purge := Next_Midnight;
                     --  ignored/ keeps a refused activity, personal data
                     --  and all, as long as the spool's terminal keeps
                     --  a payload, and no longer.
                     declare
                        Removed : Natural;
                     begin
                        if not Stabbypossum_Storage.Clear_Ignored
                          (Config, Needle => "",
                           Older_Than =>
                             Ada.Calendar.Clock
                             - Duration (Config.Spool_Terminal_Retention_Days)
                               * 86_400.0,
                           Removed => Removed)
                        then
                           Stabbypossum_Log.Error_XULF
                             (Context => "storage.ignored",
                              Event   => "sweep-failed",
                              Reason  => "sweep-incomplete",
                              File    => "src/app/stabbypossum.adb",
                              Line    => 1,
                              Extra   =>
                                Stabbypossum_Log.Field ("removed", Removed)
                                & Stabbypossum_Log.Field ("retry", "true"),
                              Required_Fields => "removed,retry");
                        elsif Removed > 0 then
                           Stabbypossum_Log.Info_XULF
                             (Context => "storage.ignored",
                              Event   => "removed",
                              Reason  => "retention",
                              File    => "src/app/stabbypossum.adb",
                              Line    => 1,
                              Extra   =>
                                Stabbypossum_Log.Field ("removed", Removed)
                                & Stabbypossum_Log.Field
                                  ("retention-days",
                                   Config.Spool_Terminal_Retention_Days),
                              Required_Fields => "removed,retention-days");
                        end if;
                     end;
                  end if;
                  Stabbypossum_Host_Resources.Return_Free_Memory;
                  Stabbypossum_Protocol_Health.Run (Config);
               end if;

               if Ada.Calendar.Clock >= Next_Federated_Trim then
                  Next_Federated_Trim := Ada.Calendar.Clock + 3600.0;
                  Stabbypossum_Queue.Trim_Federated (Config);
               end if;

               if Ada.Calendar.Clock >= Next_Lane_Sweep then
                  Next_Lane_Sweep := Ada.Calendar.Clock + 3600.0;
                  Stabbypossum_Spool_IO.V2.Move_Old_Door_Into_Lanes
                    (Ada.Strings.Unbounded.To_String (Config.Basedir),
                     Stabbypossum_Spool_V2_Runtime.Generation);
               end if;

               if Ada.Calendar.Clock > Next_Purge then
                  Next_Purge := Ada.Calendar.Clock + 24.0 * 60.0 * 60.0;
                  if not Stabbypossum_Storage.Enqueue_Purge (Config) then
                     Stabbypossum_Log.Error_XULF
                       (Context => "app.queue-loop",
                        Event   => "enqueue-failed",
                        Reason  => "purge-enqueue-failed",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 463,
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "enqueue-purge")
                          & Stabbypossum_Log.Field ("cycle", Integer (Cycle))
                          & Stabbypossum_Log.Field ("retry", "true"));
                  end if;
               end if;

               if Ada.Calendar.Clock > Next_RSS then
                  --  The Feeds page says how often; read when due, so a
                  --  change counts from the next reading.
                  Next_RSS :=
                    Ada.Calendar.Clock
                    + Duration
                        (Stabbypossum_Feeds.Current_Settings (Config)
                           .Poll_Minutes * 60);
                  if not Stabbypossum_Storage.Enqueue_RSS_Hashtag_Poll (Config)
                  then
                     Stabbypossum_Log.Error_XULF
                       (Context => "app.queue-loop",
                        Event   => "enqueue-failed",
                        Reason  => "rss-hashtag-poll-enqueue-failed",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 480,
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("action", "enqueue-rss-hashtag-poll")
                          & Stabbypossum_Log.Field ("cycle", Integer (Cycle))
                          & Stabbypossum_Log.Field ("retry", "true"));
                  end if;
               end if;

               if Stabbypossum_Queue_Worker_Helpers.Should_Sleep (Decision) then
                  Stabbypossum_Log.Debug_XULF
                    (Context => "app.queue-loop",
                     Event   => "cycle",
                     Reason  => "idle",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 497,
                     Site    => "xulf-5b77997f-7f70-4806-aee5-a718448f0df6",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "process-users")
                       & Stabbypossum_Log.Field
                         ("basedir",
                          Ada.Strings.Unbounded.To_String (Config.Basedir))
                       & Stabbypossum_Log.Field ("cycle", Integer (Cycle))
                       & Stabbypossum_Log.Field
                         ("processed-count", Integer (Count))
                       & Stabbypossum_Log.Field
                         ("sleep-seconds", Integer (Decision.Sleep_Seconds))
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,basedir,cycle,processed-count,"
                       & "sleep-seconds,retry");
                  --  Maintenance has no folder to be woken for.
                  delay Duration (Decision.Sleep_Seconds);
               else
                  Stabbypossum_Log.Debug_XULF
                    (Context => "app.queue-loop",
                     Event   => "cycle",
                     Reason  => "work-processed",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 518,
                     Site    => "xulf-714175de-e206-4bd5-b9c0-496fa4f0c050",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "process-users")
                       & Stabbypossum_Log.Field
                         ("basedir",
                          Ada.Strings.Unbounded.To_String (Config.Basedir))
                       & Stabbypossum_Log.Field ("cycle", Integer (Cycle))
                       & Stabbypossum_Log.Field
                         ("processed-count", Integer (Count))
                       & Stabbypossum_Log.Field
                         ("sleep-seconds", Integer (Decision.Sleep_Seconds))
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,basedir,cycle,processed-count,"
                       & "sleep-seconds,retry");
               end if;
            end;
         exception
            when Error : others =>
               Stabbypossum_Log.Error_XULF
                 (Context => "app.queue-loop",
                  Event   => "cycle-failed",
                  Reason  => "exception",
                  File    => "src/app/stabbypossum.adb",
                  Line    => 541,
                  Extra   =>
                    Stabbypossum_Log.Field
                      ("basedir",
                       Ada.Strings.Unbounded.To_String (Config.Basedir))
                    & Stabbypossum_Log.Field ("cycle", Integer (Cycle))
                    & Stabbypossum_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Stabbypossum_Log.Field ("retry", "true"));
               delay Duration
                 (Stabbypossum_Queue_Worker_Helpers.Worker_Idle_Sleep_Seconds);
         end;
      end loop;
   end Run_Queue_Loop;

   --  Every thread reads every partition on the disk, at every pass: a
   --  partition born after startup is read at the next one.
   procedure Open_Session
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Session : in out Stabbypossum_Sanitizer_Session.Session) is
   begin
      Stabbypossum_Sanitizer_Session.Open
        (Session,
         Ada.Strings.Unbounded.To_String (Config.Basedir),
         Stabbypossum_Spool_V2_Runtime.Generation);
   end Open_Session;

   procedure Serve (Port : Natural; Basedir : String) is
      Config : constant Stabbypossum_Server_Config.Server_Config :=
        Stabbypossum_Server_Config.Load (Basedir);
      Background_Queue : constant Boolean :=
        not (Ada.Environment_Variables.Exists
               ("STABBYPOSSUM_NO_BACKGROUND_QUEUE")
             and then Ada.Environment_Variables.Value
               ("STABBYPOSSUM_NO_BACKGROUND_QUEUE") = "1");
      --  The journal of the memory states: one writer, the one object
      --  every memory state's thread hands lines to.
      Journal_Writer : Stabbypossum_Spool_Journal.Writer;
      --  Reads the spool's gauges, says which state stopped.
      Spool_Watchdog : Stabbypossum_Spool_Watchdog.Watchdog;
   begin
      if Port = 0 then
         abort Journal_Writer;
         abort Spool_Watchdog;
         return;
      end if;

      Stabbypossum_Log.Initialize (Config.Debug);
      Stabbypossum_Dead_Instances.Configure
        (Ada.Strings.Unbounded.To_String (Config.Basedir),
         Config.Dead_Instance_Days);
      Stabbypossum_Dead_Instances.Migrate (Config);
      Stabbypossum_Stats.Configure
        (Ada.Strings.Unbounded.To_String (Config.Basedir));
      Stabbypossum_Emoji_Content.Start_Bundled_Emoji_Catalog_Load;
      Stabbypossum_Log.Debug_XULF
        (Context => "app.config",
         Event   => "loaded",
         Reason  => "server-startup",
         File    => "src/app/stabbypossum.adb",
         Line    => 364,
         Site    => "xulf-b24f5f4f-9968-49b4-8200-20b308fafa7f",
         Extra   =>
           Stabbypossum_Log.Field
             ("basedir", Ada.Strings.Unbounded.To_String (Config.Basedir))
           & Stabbypossum_Log.Field
             ("host", Ada.Strings.Unbounded.To_String (Config.Host))
           & Stabbypossum_Log.Field
             ("prefix", Ada.Strings.Unbounded.To_String (Config.Prefix))
           & Stabbypossum_Log.Field
             ("address", Ada.Strings.Unbounded.To_String (Config.Address))
           & Stabbypossum_Log.Field ("port", Integer (Config.Port))
           & Stabbypossum_Log.Field
             ("protocol", Ada.Strings.Unbounded.To_String (Config.Protocol))
           & Stabbypossum_Log.Field
             ("baseurl", Ada.Strings.Unbounded.To_String (Config.Baseurl))
           & Stabbypossum_Log.Field
             ("title", Ada.Strings.Unbounded.To_String (Config.Title))
           & Stabbypossum_Log.Field
             ("short-description-bytes",
              Integer
                (Ada.Strings.Unbounded.Length (Config.Short_Description)))
           & Stabbypossum_Log.Field
             ("favicon-url", Ada.Strings.Unbounded.To_String
                (Config.Favicon_URL))
           & Stabbypossum_Log.Field
             ("admin-email", Ada.Strings.Unbounded.To_String
                (Config.Admin_Email))
           & Stabbypossum_Log.Field
             ("admin-account", Ada.Strings.Unbounded.To_String
                (Config.Admin_Account))
           & Stabbypossum_Log.Field
             ("vkey-present",
              Boolean'Image
                (Ada.Strings.Unbounded.Length (Config.VKey) > 0))
           & Stabbypossum_Log.Field
             ("vkey-mask",
              Stabbypossum_Log.Masked
                (Ada.Strings.Unbounded.To_String (Config.VKey)))
           & Stabbypossum_Log.Field ("debug", Boolean'Image (Config.Debug))
           & Stabbypossum_Log.Field
             ("background-queue", Boolean'Image (Background_Queue))
           & Stabbypossum_Log.Field
             ("queue-retry-minutes", Integer (Config.Queue_Retry_Minutes))
           & Stabbypossum_Log.Field
             ("queue-retry-max", Integer (Config.Queue_Retry_Max))
           & Stabbypossum_Log.Field
             ("queue-timeout", Integer (Config.Queue_Timeout))
           & Stabbypossum_Log.Field
             ("queue-timeout-2", Integer (Config.Queue_Timeout_2))
           & Stabbypossum_Log.Field
             ("dead-instance-days", Integer (Config.Dead_Instance_Days))
           & Stabbypossum_Log.Field
             ("rss-hashtag-poll-hours",
              Integer (Config.RSS_Hashtag_Poll_Hours))
           & Stabbypossum_Log.Field
             ("max-public-entries", Integer (Config.Max_Public_Entries))
           & Stabbypossum_Log.Field
             ("max-poll-options", Integer (Config.Max_Poll_Options))
           & Stabbypossum_Log.Field
             ("max-poll-option-length",
              Integer (Config.Max_Poll_Option_Length))
           & Stabbypossum_Log.Field
             ("timeline-purge-days", Integer (Config.Timeline_Purge_Days))
           & Stabbypossum_Log.Field
             ("local-purge-days", Integer (Config.Local_Purge_Days))
           & Stabbypossum_Log.Field
             ("spool-terminal-retention-days",
              Integer (Config.Spool_Terminal_Retention_Days))
           & Stabbypossum_Log.Field
             ("min-account-age", Integer (Config.Min_Account_Age))
           & Stabbypossum_Log.Field
             ("propagate-local-purge",
              Boolean'Image (Config.Propagate_Local_Purge))
           & Stabbypossum_Log.Field
             ("keep-replied-posts", Boolean'Image (Config.Keep_Replied_Posts))
           & Stabbypossum_Log.Field
             ("keep-replied-me", Boolean'Image (Config.Keep_Replied_Me))
           & Stabbypossum_Log.Field
             ("shared-inboxes", Boolean'Image (Config.Shared_Inboxes))
           & Stabbypossum_Log.Field
             ("purge-static", Boolean'Image (Config.Purge_Static))
           & Stabbypossum_Log.Field
             ("disable-emojireact",
              Boolean'Image (Config.Disable_EmojiReact))
           & Stabbypossum_Log.Field
             ("disable-block-notifications",
              Boolean'Image (Config.Disable_Block_Notifications)),
         Required_Fields =>
           "basedir,host,prefix,address,port,protocol,baseurl,title,"
           & "short-description-bytes,favicon-url,admin-email,"
           & "admin-account,vkey-present,vkey-mask,debug,"
           & "background-queue,queue-retry-minutes,queue-retry-max,"
           & "queue-timeout,queue-timeout-2,max-failing-days,"
           & "rss-hashtag-poll-hours,max-public-entries,"
           & "max-poll-options,max-poll-option-length,"
           & "timeline-purge-days,local-purge-days,"
           & "spool-terminal-retention-days,min-account-age,"
           & "propagate-local-purge,keep-replied-posts,keep-replied-me,"
           & "shared-inboxes,purge-static,disable-inbox-collection,"
           & "disable-emojireact,disable-block-notifications");
      Bootstrap_Admin (Config);
      --  Before the spool is activated, so the retired blog partitions are
      --  gone when it scans its folders.
      Stabbypossum_Blog_Retirement.Run (Config);
      declare
         use type Stabbypossum_Spool_V2_Activation.Activation_Status;
         Activation : Stabbypossum_Spool_V2_Activation.Activation_Status;
      begin
         --  Every partition builds and repairs its own layout when it is
         --  opened, so a partition that is not ready now can well be ready
         --  at its first use.  Refusing to start the whole server for it
         --  is what turned one bad partition into an outage: report it
         --  loudly, once per attempt, and serve.
         for Attempt in 1 .. 3 loop
            Stabbypossum_Spool_V2_Activation.Prepare (Config, Activation);
            exit when
              Activation = Stabbypossum_Spool_V2_Activation.Activation_Ready;
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.activation",
               Event   => "startup-barrier-failed",
               Reason  => "authoritative-spool-unavailable",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Site    => "xulf-12ce4b89-8fac-4816-82a5-c99842ca1a2a",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "prepare-spool-v2")
                 & Stabbypossum_Log.Field
                   ("status",
                    Stabbypossum_Spool_V2_Activation.Activation_Status'Image
                      (Activation))
                 & Stabbypossum_Log.Field ("attempt", Attempt)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "action,status,attempt,retry");
            exit when Attempt = 3;
            delay 2.0;
         end loop;
         if Activation /= Stabbypossum_Spool_V2_Activation.Activation_Ready then
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.activation",
               Event   => "starting-degraded",
               Reason  => "spool-not-ready-serving-anyway",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Site    => "xulf-e8b2f7d2-e76a-4d94-8b39-9d5bc41059e4",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "prepare-spool-v2")
                 & Stabbypossum_Log.Field
                   ("status",
                    Stabbypossum_Spool_V2_Activation.Activation_Status'Image
                      (Activation))
                 & Stabbypossum_Log.Field ("retry", "per-partition-on-use"),
               Required_Fields => "action,status,retry");
         end if;
      end;
      --  From here a publication made before the spool has started is
      --  refused ("spool starting"), not written into a folder that the
      --  tmp worker's one listing could miss.
      Stabbypossum_Spool_IO.V2.Set_Server_Mode;
      Stabbypossum_HTTP.Initialize (Config);
      Stabbypossum_Log.Info_XULF
        (Context => "app.server",
         Event   => "start-begin",
         Reason  => "server-bind-start",
         File    => "src/app/stabbypossum.adb",
         Line    => 653,
         Site    => "xulf-2a88ef6e-55cd-4cd6-9dc9-2d2d60f77643",
         Extra   =>
           Stabbypossum_Log.Field ("action", "bind")
           & Stabbypossum_Log.Field
             ("address", Ada.Strings.Unbounded.To_String (Config.Address))
           & Stabbypossum_Log.Field ("port", Integer (Port))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "action,address,port,retry");

      declare
         Base : constant String :=
           Ada.Strings.Unbounded.To_String (Config.Basedir);
         PID_Path : constant String :=
           Ada.Directories.Compose (Base, "server.pid");
         State_Path : constant String :=
           Ada.Directories.Compose (Base, "server.state.json");
         PID : constant Integer :=
           GNAT.OS_Lib.Pid_To_Integer (GNAT.OS_Lib.Current_Process_Id);
         Started : constant Natural := Unix_Now;
      begin
         if not Write_Text_File
           (PID_Path, Image (Natural (PID)) & ASCII.LF)
         then
            Stabbypossum_Log.Error_XULF
              (Context => "app.server",
               Event   => "write-failed",
               Reason  => "server-pid-write-failed",
               File    => "src/app/stabbypossum.adb",
               Line    => 524,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "write-server-pid")
                 & Stabbypossum_Log.Field ("path", PID_Path)
                 & Stabbypossum_Log.Field ("retry", "false"));
         end if;

         if not Write_Text_File
           (State_Path, "{""started"":" & Image (Started) & ","
            & """threads"":4,"
            & """job_fifo_size"":0,"
            & """peak_job_fifo_size"":0}"
            & ASCII.LF)
         then
            Stabbypossum_Log.Error_XULF
              (Context => "app.server",
               Event   => "write-failed",
               Reason  => "server-state-write-failed",
               File    => "src/app/stabbypossum.adb",
               Line    => 539,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "write-server-state")
                 & Stabbypossum_Log.Field ("path", State_Path)
                 & Stabbypossum_Log.Field ("retry", "false"));
         end if;
      end;

      Stabbypossum_Fault_Hang.Arm_From_Environment;
      Spool_Watchdog.Start;

      declare
         task Ingress_Worker is
            entry Start;
            entry Ready (Success : out Boolean);
         end Ingress_Worker;

         task Validation_Worker is
            entry Start;
            entry Ready (Success : out Boolean);
         end Validation_Worker;

         --  One folder, one thread.  terminal had none: the sweep was
         --  written, reachable only from the command line, and called by
         --  nothing.
         task Sent_Worker;
         task Delivered_Worker;
         task Terminal_Worker;

         --  After each turn of a memory state's thread: its gauge, and
         --  while its folders still hold what an earlier release left, one
         --  more batch of them taken into its queue.
         procedure Note_Memory_Turn
           (Folder  : Stabbypossum_Spool_Helpers.V2_Worker_Folder;
            Legacy  : in out Stabbypossum_Spool_IO.V2.Legacy_Cursor;
            Drained : in out Boolean;
            Moved_One : Boolean)
         is
            package Gauges renames Stabbypossum_Spool_Gauges;
            Which : constant Gauges.Gauge := Gauges.Of_State (Folder);
            Moved : Natural;
         begin
            if not Stabbypossum_Spool_IO.V2.Memory_Active then
               return;
            end if;
            if Moved_One then
               Gauges.Advance (Which);
            end if;
            if not Drained then
               Stabbypossum_Spool_IO.V2.Drain_Legacy
                 (Legacy, Folder, 64, Moved, Drained);
            end if;
            Gauges.Set_Backlog
              (Which,
               Stabbypossum_Spool_Queues.Places
                 (if Folder in Stabbypossum_Spool_Helpers.V2_Ingress
                  then Stabbypossum_Spool_Queues.Ingress
                  else Stabbypossum_Spool_Queues.Validation));
            Gauges.Doing (Which, Gauges.Op_Waiting_For_Work);
         end Note_Memory_Turn;

         task body Ingress_Worker is
            use type Stabbypossum_Sanitizer_Session.Cycle_Status;

            State : Stabbypossum_Sanitizer_Session.Session;
            Cycle_Status : Stabbypossum_Sanitizer_Session.Cycle_Status;
            Result : Stabbypossum_Spool_Sanitizer.Sanitizer_Result;
            Legacy : Stabbypossum_Spool_IO.V2.Legacy_Cursor;
            Drained : Boolean := False;
         begin
            accept Start;
            Open_Session (Config, State);
            accept Ready (Success : out Boolean) do
               Success := True;
            end Ready;
            loop
               begin
                  Stabbypossum_Sanitizer_Session.Process_One
                    (State,
                     Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
                     Cycle_Status,
                     Result);
                  if Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Partition_Invalid
                  then
                     Stabbypossum_Log.Error_XULF
                       (Context => "spool-v2.sanitizer",
                        Event   => "pass-failed",
                        Reason  => "partition-unreadable",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-961cf3bd-cdd8-4123-a045-5b2768dad74a",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "retry-pass")
                          & Stabbypossum_Log.Field
                            ("result",
                             Stabbypossum_Spool_Sanitizer.Sanitizer_Result'Image
                               (Result))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "action,result,retry");
                     delay 1.0;
                  elsif Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Idle
                    and then not Stabbypossum_Spool_IO.V2.Memory_Active
                  then
                     Stabbypossum_Spool_Wakeup.Wait
                       (Stabbypossum_Spool_Helpers.V2_Ingress,
                        Stabbypossum_Spool_Wakeup.Rescan);
                  end if;
                  Note_Memory_Turn
                    (Stabbypossum_Spool_Helpers.V2_Ingress, Legacy, Drained,
                     Cycle_Status =
                       Stabbypossum_Sanitizer_Session.Sanitizer_Processed);

               --  The handler is inside the cycle: a folder whose thread
               --  has ended is never served again.
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => "spool-v2.sanitizer",
                        Event   => "cycle-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-5e2a9c47-1d8b-4f60-93a7-c4b0e8d21f65",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "exception,retry");
                     delay 1.0;
               end;
            end loop;
         exception
            when Error : others =>
               Stabbypossum_Log.Error_XULF
                 (Context => "spool-v2.sanitizer",
                  Event   => "worker-failed",
                  Reason  => "exception",
                  File    => "src/app/stabbypossum.adb",
                  Line    => 1,
                  Site    => "xulf-b303bc36-9d6e-47a3-9f8c-101037c7a4f4",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "sanitize-loop")
                    & Stabbypossum_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,exception,retry");
         end Ingress_Worker;

         task body Validation_Worker is
            use type Stabbypossum_Sanitizer_Session.Cycle_Status;

            State : Stabbypossum_Sanitizer_Session.Session;
            Cycle_Status : Stabbypossum_Sanitizer_Session.Cycle_Status;
            Result : Stabbypossum_Spool_Validator.Validator_Result;
            Legacy : Stabbypossum_Spool_IO.V2.Legacy_Cursor;
            Drained : Boolean := False;
         begin
            accept Start;
            Open_Session (Config, State);
            accept Ready (Success : out Boolean) do
               Success := True;
            end Ready;
            loop
               begin
                  Stabbypossum_Sanitizer_Session.Validate_One
                    (State, Config,
                     Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
                     Cycle_Status,
                     Result);
                  if Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Partition_Invalid
                  then
                     Stabbypossum_Log.Error_XULF
                       (Context => "spool-v2.validator",
                        Event   => "pass-failed",
                        Reason  => "partition-unreadable",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-961cf3bd-cdd8-4123-a045-5b2768dad74a",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "retry-pass")
                          & Stabbypossum_Log.Field
                            ("result",
                             Stabbypossum_Spool_Validator.Validator_Result'Image
                               (Result))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "action,result,retry");
                     delay 1.0;
                  elsif Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Idle
                    and then not Stabbypossum_Spool_IO.V2.Memory_Active
                  then
                     Stabbypossum_Spool_Wakeup.Wait
                       (Stabbypossum_Spool_Helpers.V2_Validation,
                        Stabbypossum_Spool_Wakeup.Rescan);
                  end if;
                  Note_Memory_Turn
                    (Stabbypossum_Spool_Helpers.V2_Validation, Legacy, Drained,
                     Cycle_Status =
                       Stabbypossum_Sanitizer_Session.Sanitizer_Processed);

               --  The handler is inside the cycle: a folder whose thread
               --  has ended is never served again.
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => "spool-v2.validator",
                        Event   => "cycle-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-8c71f3d2-6a4e-4b19-a5d0-2f9e7c3b8a16",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "exception,retry");
                     delay 1.0;
               end;
            end loop;
         exception
            when Error : others =>
               Stabbypossum_Log.Error_XULF
                 (Context => "spool-v2.validator",
                  Event   => "worker-failed",
                  Reason  => "exception",
                  File    => "src/app/stabbypossum.adb",
                  Line    => 1,
                  Site    => "xulf-b303bc36-9d6e-47a3-9f8c-101037c7a4f4",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "sanitize-loop")
                    & Stabbypossum_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,exception,retry");
         end Validation_Worker;

         --  One folder, one thread.  Four folders hold a payload until
         --  an hour written in it arrives, and their whole job is to
         --  move it on when that hour comes.
         --  tmp -> Tmp_Worker.  Everything from outside lands here and
         --  this is the only thread that reads it.
         task Tmp_Worker is
            entry Start;
         end Tmp_Worker;
         task Tarpit_Worker is
            entry Start;
         end Tarpit_Worker;
         task Rate_Worker is
            entry Start;
         end Rate_Worker;
         task Scheduling_Worker is
            entry Start;
         end Scheduling_Worker;
         --  One waiting room per lane, one thread per room: it reads the
         --  clock and moves what is due back to its own lane's door.
         task type Deferred_Worker is
            entry Start (Lane : Stabbypossum_Spool_Helpers.V2_Lane);
         end Deferred_Worker;
         Deferred_Workers : array (Stabbypossum_Spool_Helpers.V2_Lane)
           of Deferred_Worker;
         task Stalled_Worker is
            entry Start;
         end Stalled_Worker;

         --  terminal -> Terminal_Worker -> (none).  The payload has
         --  stopped; the only decision left is whether it is old enough
         --  to delete, taken per file by the sweep this calls.
         --
         --  It comes round on the hour rather than once every seven
         --  days: the age is read off each payload, so a short cycle
         --  costs a directory walk and a server redeployed every few
         --  minutes still sweeps, which a seven-day timer would not.
         --  The four timed folders differ only in which folder they
         --  read and which they move to, so they are one body with
         --  four sets of arguments rather than four bodies.
         procedure Run_Timed_Folder
           (Folder  : Stabbypossum_Spool_Helpers.V2_Spool_State;
            Target  : Stabbypossum_Spool_Helpers.V2_Spool_State;
            Reason  : Stabbypossum_Spool_Helpers.V2_Transition_Reason;
            Context : String)
         is
            use type Stabbypossum_Sanitizer_Session.Cycle_Status;
            State : Stabbypossum_Sanitizer_Session.Session;
            Cycle_Status : Stabbypossum_Sanitizer_Session.Cycle_Status;
         begin
            Open_Session (Config, State);
            loop
               --  The handler is inside the cycle.  A folder whose
               --  thread has ended is never served again, and a
               --  payload in it never reaches a final state.
               begin
                  if Folder in Stabbypossum_Spool_Helpers.V2_Deferred_State
                    and then Stabbypossum_Spool_IO.V2.Memory_Active
                  then
                     --  A lane's room, the lane in memory: one listing a
                     --  pass, and a full lane's outputs passed over.
                     declare
                        Held : Natural;
                     begin
                        Stabbypossum_Sanitizer_Session.Promote_Room
                          (State, Folder,
                           Stabbypossum_Durable_Spool.V2
                             .Current_Unix_Microseconds,
                           Cycle_Status, Held);
                        if Cycle_Status /=
                          Stabbypossum_Sanitizer_Session.Sanitizer_Processed
                        then
                           --  What waits for the lane is not this room's
                           --  to move: no backlog for the watchdog.
                           Stabbypossum_Spool_Gauges.Set_Backlog
                             (Stabbypossum_Spool_Gauges.Of_State (Folder), 0);
                        end if;
                     end;
                  else
                     Stabbypossum_Sanitizer_Session.Promote_One
                       (State, Folder, Target, Reason,
                        Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
                        Cycle_Status);
                  end if;
                  if Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Processed
                  then
                     Stabbypossum_Spool_Gauges.Advance
                       (Stabbypossum_Spool_Gauges.Of_State (Folder));
                  end if;
                  Stabbypossum_Spool_Gauges.Doing
                    (Stabbypossum_Spool_Gauges.Of_State (Folder),
                     Stabbypossum_Spool_Gauges.Op_Waiting_For_Work);
                  if Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Partition_Invalid
                  then
                     delay 1.0;
                  elsif Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Idle
                  then
                     --  Until the next hour it holds comes, or something
                     --  lands in the folder.
                     Stabbypossum_Spool_Wakeup.Wait
                       (Folder,
                        Stabbypossum_Spool_Wakeup.Until_Due
                          (Stabbypossum_Sanitizer_Session.Next_Due (State),
                           Stabbypossum_Durable_Spool.V2
                             .Current_Unix_Microseconds));
                  end if;
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => Context,
                        Event   => "cycle-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-4d8e0c76-1b52-49af-a3e0-8f6172c95bd4",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "promote")
                          & Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "action,exception,retry");
                     delay 1.0;
               end;
            end loop;
         end Run_Timed_Folder;

         task body Tmp_Worker is
            use type Stabbypossum_Sanitizer_Session.Cycle_Status;
            State : Stabbypossum_Sanitizer_Session.Session;
            Cycle_Status : Stabbypossum_Sanitizer_Session.Cycle_Status;
            --  The tmp files an earlier release left, taken into the
            --  queue a batch at a time between turns of work.
            Legacy : Stabbypossum_Spool_IO.V2.Legacy_Cursor;
            Drained : Boolean := False;
            Moved : Natural;
         begin
            accept Start;
            Open_Session (Config, State);
            loop
               begin
                  if Stabbypossum_Spool_IO.V2.Memory_Active then
                     if not Drained then
                        Stabbypossum_Spool_IO.V2.Drain_Legacy
                          (Legacy, Stabbypossum_Spool_Helpers.V2_Tmp, 64,
                           Moved, Drained);
                     end if;
                     Stabbypossum_Spool_Gauges.Set_Backlog
                       (Stabbypossum_Spool_Gauges.G_Tmp,
                        Stabbypossum_Spool_Queues.Places
                          (Stabbypossum_Spool_Queues.Tmp));
                     Stabbypossum_Spool_Gauges.Doing
                       (Stabbypossum_Spool_Gauges.G_Tmp,
                        Stabbypossum_Spool_Gauges.Op_Waiting_For_Work);
                     Stabbypossum_Sanitizer_Session.Route_One
                       (State, Config,
                        Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
                        Cycle_Status, Wait => (if Drained then 60.0 else 0.0));
                     if Cycle_Status =
                       Stabbypossum_Sanitizer_Session.Sanitizer_Processed
                     then
                        Stabbypossum_Spool_Gauges.Advance
                          (Stabbypossum_Spool_Gauges.G_Tmp);
                     elsif Cycle_Status =
                       Stabbypossum_Sanitizer_Session.Sanitizer_Partition_Invalid
                     then
                        delay 1.0;
                     end if;
                     goto Next_Turn;
                  end if;
                  Stabbypossum_Sanitizer_Session.Route_One
                    (State, Config,
                     Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
                     Cycle_Status);
                  if Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Processed
                  then
                     Stabbypossum_Spool_Gauges.Advance
                       (Stabbypossum_Spool_Gauges.G_Tmp);
                  else
                     --  Nothing left to route: nothing waits in tmp.
                     Stabbypossum_Spool_Gauges.Set_Backlog
                       (Stabbypossum_Spool_Gauges.G_Tmp, 0);
                  end if;
                  Stabbypossum_Spool_Gauges.Doing
                    (Stabbypossum_Spool_Gauges.G_Tmp,
                     Stabbypossum_Spool_Gauges.Op_Waiting_For_Work);
                  if Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Partition_Invalid
                  then
                     delay 1.0;
                  elsif Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Idle
                  then
                     Stabbypossum_Spool_Wakeup.Wait
                       (Stabbypossum_Spool_Helpers.V2_Tmp,
                        Stabbypossum_Spool_Wakeup.Rescan);
                  end if;
                  <<Next_Turn>>
                  null;
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => "spool.tmp",
                        Event   => "cycle-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-9a03e5c1-4b7d-4268-81f0-53e9c2a71bd4",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "route-tmp")
                          & Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "action,exception,retry");
                     delay 1.0;
               end;
            end loop;
         end Tmp_Worker;

         task body Tarpit_Worker is
         begin
            accept Start;
            Run_Timed_Folder
              (Stabbypossum_Spool_Helpers.V2_Tarpit,
               Stabbypossum_Spool_Helpers.V2_Ingress,
               Stabbypossum_Spool_Helpers.V2_Tarpit_Elapsed,
               "spool.tarpit");
         end Tarpit_Worker;

         --  rate -> Rate_Worker.  One thread, so the counts it keeps
         --  have one writer.
         task body Rate_Worker is
            use type Stabbypossum_Sanitizer_Session.Cycle_Status;
            State : Stabbypossum_Sanitizer_Session.Session;
            Cycle_Status : Stabbypossum_Sanitizer_Session.Cycle_Status;
         begin
            accept Start;
            Open_Session (Config, State);
            loop
               begin
                  Stabbypossum_Sanitizer_Session.Rate_One
                    (State, Config,
                     Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
                     Cycle_Status);
                  if Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Processed
                  then
                     Stabbypossum_Spool_Gauges.Advance
                       (Stabbypossum_Spool_Gauges.G_Rate);
                  end if;
                  Stabbypossum_Spool_Gauges.Doing
                    (Stabbypossum_Spool_Gauges.G_Rate,
                     Stabbypossum_Spool_Gauges.Op_Waiting_For_Work);
                  if Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Partition_Invalid
                  then
                     delay 1.0;
                  elsif Cycle_Status =
                    Stabbypossum_Sanitizer_Session.Sanitizer_Idle
                  then
                     Stabbypossum_Spool_Wakeup.Wait
                       (Stabbypossum_Spool_Helpers.V2_Rate,
                        Stabbypossum_Spool_Wakeup.Until_Due
                          (Stabbypossum_Sanitizer_Session.Next_Due (State),
                           Stabbypossum_Durable_Spool.V2
                             .Current_Unix_Microseconds));
                  end if;
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => "spool.rate",
                        Event   => "cycle-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-7f2b5d93-0a46-4e1c-9b38-6d4e2a1f8c07",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "rate")
                          & Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "action,exception,retry");
                     delay 1.0;
               end;
            end loop;
         end Rate_Worker;

         task body Scheduling_Worker is
         begin
            accept Start;
            Run_Timed_Folder
              (Stabbypossum_Spool_Helpers.V2_Scheduling,
               Stabbypossum_Spool_Helpers.V2_Ready,
               Stabbypossum_Spool_Helpers.V2_Schedule_Due,
               "spool.scheduling");
         end Scheduling_Worker;

         task body Deferred_Worker is
            My_Lane : Stabbypossum_Spool_Helpers.V2_Lane := 0;
         begin
            accept Start (Lane : Stabbypossum_Spool_Helpers.V2_Lane) do
               My_Lane := Lane;
            end Start;
            Run_Timed_Folder
              (Stabbypossum_Spool_Helpers.V2_Deferred_Of (My_Lane),
               Stabbypossum_Spool_Helpers.V2_Egress_Of (My_Lane),
               Stabbypossum_Spool_Helpers.V2_Deferred_Due,
               "spool."
               & Stabbypossum_Spool_Helpers.V2_State_Directory_Name
                   (Stabbypossum_Spool_Helpers.V2_Deferred_Of (My_Lane)));
         end Deferred_Worker;

         task body Stalled_Worker is
         begin
            accept Start;
            Run_Timed_Folder
              (Stabbypossum_Spool_Helpers.V2_Stalled,
               Stabbypossum_Spool_Helpers.V2_Local,
               Stabbypossum_Spool_Helpers.V2_Stalled_Due,
               "spool.stalled");
         end Stalled_Worker;

         --  The three final folders.  A payload here does not move
         --  again; the only decision left is whether to delete it, and
         --  that is one question per file.
         --
         --    sent       delete now       it has been sent
         --    delivered  delete now       it has been delivered
         --    terminal   delete after N   it stopped, kept to be read
         procedure Run_Final_Folder
           (Folder   : Stabbypossum_Spool_Helpers.V2_Final_State;
            Max_Age  : Natural;
            Interval : Duration;
            Context  : String)
         is
            --  Let recovery finish before walking the tree it is
            --  rebuilding its index from.
            First_Delay : constant Duration := 60.0;
         begin
            delay First_Delay;
            loop
               --  The handler is inside the cycle, not around it.  A
               --  handler that wraps the loop logs once and lets the
               --  task end, and a folder whose thread has ended is
               --  never served again for the life of the process --
               --  which is the one way this machine can strand a
               --  payload without deleting it.  Every worker must come
               --  back round.
               begin
                  if not Stabbypossum_Spool_Retention.Purge_Folder
                    (Config, Folder, Max_Age)
                  then
                     Stabbypossum_Log.Error_XULF
                       (Context => Context,
                        Event   => "sweep-failed",
                        Reason  => "sweep-incomplete",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-7e1a4d29-05cb-4f83-9a76-3b8c2e5d1f04",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "sweep-terminal")
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "action,retry");
                  end if;
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => Context,
                        Event   => "cycle-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-2a6f8b13-9d4e-47c0-85a1-6e3d9f07b2c5",
                        Extra   =>
                          Stabbypossum_Log.Field ("action", "sweep-terminal")
                          & Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "action,exception,retry");
               end;
               delay Interval;
            end loop;
         end Run_Final_Folder;

         task body Sent_Worker is
         begin
            Run_Final_Folder
              (Stabbypossum_Spool_Helpers.V2_Sent, 0, 5.0, "spool.sent");
         end Sent_Worker;

         task body Delivered_Worker is
         begin
            Run_Final_Folder
              (Stabbypossum_Spool_Helpers.V2_Delivered, 0, 5.0,
               "spool.delivered");
         end Delivered_Worker;

         task body Terminal_Worker is
         begin
            Run_Final_Folder
              (Stabbypossum_Spool_Helpers.V2_Terminal,
               Config.Spool_Terminal_Retention_Days, 3600.0,
               "spool.terminal");
         end Terminal_Worker;

         --  Once a day, the groups every account follows are read again:
         --  what each allows, and whether it is still there.  The first
         --  pass waits ten minutes, so a restart does not refetch them
         --  all while the server is starting.
         task Group_Refresh_Worker;

         task body Group_Refresh_Worker is
         begin
            delay 600.0;
            loop
               begin
                  Stabbypossum_Group_Refresh.Run_Once (Config);
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => "group.refresh",
                        Event   => "cycle-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-3f8a1c62-7e4d-49b5-a0c9-5d2e8b6f1a73",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "next-day"),
                        Required_Fields => "exception,retry");
               end;
               delay 86_400.0;
            end loop;
         end Group_Refresh_Worker;

         --  The active users' federated views, kept up with the
         --  federated timeline and their blocks (doc/block-rules.md).
         task Federated_View_Worker;

         task body Federated_View_Worker is
            Known : Stabbypossum_Federated_View.Views;
         begin
            loop
               begin
                  Stabbypossum_Federated_View.Update (Config, Known);
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => "federated-view",
                        Event   => "cycle-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-9d4c7a2e-1b6f-4e38-a5d0-3f8e2c6b9a14",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "next-pass"),
                        Required_Fields => "exception,retry");
               end;
               delay Stabbypossum_Federated_View.Every;
            end loop;
         end Federated_View_Worker;

         --  The Stats page's counts go to disk every five minutes, so a
         --  restart loses at most that much.  The same task takes the
         --  memory sample of the Memory chart, one at start and one each
         --  round, and is the only writer of its ring and file: off the
         --  spool's path, and the spool watchdog does no file I/O.
         task Stats_Flusher;

         task body Stats_Flusher is
            Memory : Stabbypossum_Memory_Samples.Writer;

            procedure Sample (Started : Boolean) is
            begin
               Stabbypossum_Memory_Samples.Add
                 (Memory, Stabbypossum_Memory_Samples.Measure (Started));
            exception
               when Error : others =>
                  Stabbypossum_Log.Error_XULF
                    (Context => "stats.memory",
                     Event   => "sample-failed",
                     Reason  => "exception",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 1,
                     Site    => "xulf-8d0c3b52-71e4-4a69-9f0b-2c6e5a1d7b38",
                     Extra   =>
                       Stabbypossum_Log.Field
                         ("exception",
                          Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "next-sample"),
                     Required_Fields => "exception,retry");
            end Sample;
         begin
            Stabbypossum_Memory_Samples.Load
              (Memory, Ada.Strings.Unbounded.To_String (Config.Basedir));
            Sample (Started => True);
            Stabbypossum_Stats_Report.Count_Disk (Config);
            loop
               delay Stabbypossum_Stats.Flush_Seconds;
               Sample (Started => False);
               Stabbypossum_Stats_Report.Count_Disk (Config);
               begin
                  if not Stabbypossum_Stats.Flush then
                     Stabbypossum_Log.Error_XULF
                       (Context => "stats",
                        Event   => "flush-failed",
                        Reason  => "write-failed",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-e5163060-7ec8-4147-84bf-b6de3926afc2",
                        Extra   =>
                          Stabbypossum_Log.Field ("retry", "next-flush"),
                        Required_Fields => "retry");
                  end if;
               exception
                  when Error : others =>
                     Stabbypossum_Log.Error_XULF
                       (Context => "stats",
                        Event   => "flush-failed",
                        Reason  => "exception",
                        File    => "src/app/stabbypossum.adb",
                        Line    => 1,
                        Site    => "xulf-28f268cc-c40d-4c6b-9ddc-0e845efd4f08",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("exception",
                             Ada.Exceptions.Exception_Name (Error))
                          & Stabbypossum_Log.Field ("retry", "next-flush"),
                        Required_Fields => "exception,retry");
               end;
            end loop;
         end Stats_Flusher;

         task Queue_Worker is
            entry Start;
         end Queue_Worker;

         --  Every spool thread waits for this one.  The memory states come
         --  back from their journal before any of them runs -- a thread
         --  that moved a message into one of them before would write it
         --  into a folder the replay no longer reads -- and they are never
         --  served from their folders instead: while the journal cannot
         --  be read and settled, the spool waits and says so, each
         --  attempt, and the HTTP server serves (what comes in waits,
         --  durable, in tmp).
         --  Purges beside the spool: a purge job only asks it.
         Maintenance : Stabbypossum_Maintenance.Runner;

         task Spool_Starter;

         task body Spool_Starter is
            Journal_Start : Stabbypossum_Spool_IO.V2.Writer_Start;
            Started : Boolean := False;
            Attempt : Natural := 0;
            Ready_Now : Boolean;
         begin
            Stabbypossum_Spool_IO.V2.Apply_Test_Caps;
            loop
               Attempt := Attempt + 1;
               begin
                  Stabbypossum_Spool_IO.V2.Start_Memory
                    (Ada.Strings.Unbounded.To_String (Config.Basedir),
                     Stabbypossum_Spool_V2_Runtime.Generation,
                     Journal_Start, Started);
               exception
                  when others =>
                     Started := False;
               end;
               exit when Started;
               Stabbypossum_Log.Error_XULF
                 (Context => "spool.memory",
                  Event   => "start-failed",
                  Reason  => "journal-not-replayed-or-settled",
                  File    => "src/app/stabbypossum.adb",
                  Line    => 1,
                  Site    => "xulf-7b0e5c29-4f81-4d36-a9c2-3e6d1b8f0a57",
                  Extra   =>
                    Stabbypossum_Log.Field ("attempt", Attempt)
                    & Stabbypossum_Log.Field ("retry", "in-5s"),
                  Required_Fields => "attempt,retry");
               delay 5.0;
            end loop;
            Journal_Writer.Start
              (Ada.Strings.Unbounded.To_String (Config.Basedir),
               Journal_Start.Segment, Journal_Start.First,
               Journal_Start.Next_Seq, Journal_Start.Holding);
            Tmp_Worker.Start;
            Tarpit_Worker.Start;
            Rate_Worker.Start;
            Scheduling_Worker.Start;
            Stalled_Worker.Start;
            for Lane in Stabbypossum_Spool_Helpers.V2_Lane loop
               Deferred_Workers (Lane).Start (Lane);
            end loop;
            Ingress_Worker.Start;
            Ingress_Worker.Ready (Ready_Now);
            Validation_Worker.Start;
            Validation_Worker.Ready (Ready_Now);
            Queue_Worker.Start;
         exception
            when Error : others =>
               Stabbypossum_Log.Error_XULF
                 (Context => "spool.memory",
                  Event   => "starter-failed",
                  Reason  => Ada.Exceptions.Exception_Name (Error),
                  File    => "src/app/stabbypossum.adb",
                  Line    => 1,
                  Site    => "xulf-2e8c4f17-6a3d-4b90-9c25-d1f7a0b3e684",
                  Extra   => Stabbypossum_Log.Field ("retry", "restart-required"),
                  Required_Fields => "retry");
         end Spool_Starter;

         task body Queue_Worker is
         begin
            accept Start;
            if Background_Queue then
               Run_Queue_Loop (Config);
            else
               Stabbypossum_Log.Info_XULF
                 (Context => "app.queue-worker",
                  Event   => "disabled",
                  Reason  => "environment",
                  File    => "src/app/stabbypossum.adb",
                  Line    => 728,
                  Extra   =>
                    Stabbypossum_Log.Field
                      ("env", "STABBYPOSSUM_NO_BACKGROUND_QUEUE")
                    & Stabbypossum_Log.Field ("value", "1")
                    & Stabbypossum_Log.Field ("retry", "false"));
            end if;
         exception
            when Error : others =>
               --  A task that dies takes its work with it and says
               --  nothing; name what happened and let the rest serve.
               Stabbypossum_Log.Error_XULF
                 (Context => "app.queue-worker",
                  Event   => "worker-stopped",
                  Reason  => Ada.Exceptions.Exception_Name (Error),
                  File    => "src/app/stabbypossum.adb",
                  Line    => 1,
                  Site    => "xulf-0f508ae1-b709-4046-8f47-4bddd1109c92",
                  Extra   =>
                    Stabbypossum_Log.Field
                      ("message", Ada.Exceptions.Exception_Message (Error))
                    & Stabbypossum_Log.Field ("retry", "restart-required"),
                  Required_Fields => "message,retry");
         end Queue_Worker;
      begin
         declare
            Server_Ready : Boolean := False;
            Upload_Dir : constant String := Ada.Directories.Compose
              (Ada.Strings.Unbounded.To_String (Config.Basedir), "tmp");
         begin
            if not Stabbypossum_FS.Create_Path_Under
              (Ada.Strings.Unbounded.To_String (Config.Basedir), Upload_Dir)
            then
               Stabbypossum_Log.Error ("http.upload directory unavailable path=" & Upload_Dir);
            end if;

            --  A stage that cannot register a partition now will retry it
            --  on its own cycles, and the partition repairs its layout
            --  every time it is opened.  Refusing to serve HTTP because of
            --  it takes the whole instance down for one bad partition, and
            --  leaves the operator with no running service to deploy over.
            --  The spool's threads are started by Spool_Starter, once the
            --  journal is read and settled; the HTTP server does not wait.

            begin
               Stabbypossum_HTTP_Service.Start
                 (Server, Stabbypossum_HTTP.Callback'Access,
                  Address => Ada.Strings.Unbounded.To_String (Config.Address),
                  Port => Port, Upload_Root => Upload_Dir,
                  Max_Body_Bytes => Stabbypossum_HTTP_In_Helpers.Max_Multipart_Length,
                  Success => Server_Ready);
               if not Server_Ready then
                  Stabbypossum_Log.Error_XULF
                    (Context => "app.server",
                     Event   => "start-failed",
                     Reason  => "native-http-bind-failed",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 1,
                     Site    => "xulf-0f508ae1-b709-4046-8f47-4bddd1109c92",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "bind")
                       & Stabbypossum_Log.Field ("port", Integer (Port))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields => "action,port,retry");
                  Ada.Command_Line.Set_Exit_Status
                    (Ada.Command_Line.Failure);
               end if;
            exception
               when Error : others =>
                  Stabbypossum_Log.Error_XULF
                    (Context => "app.server",
                     Event   => "start-failed",
                     Reason  => "server-bind-failed",
                     File    => "src/app/stabbypossum.adb",
                     Line    => 753,
                     Site    => "xulf-1fe0c8a1-5b88-4660-9472-0526d949c4e7",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "bind")
                       & Stabbypossum_Log.Field
                         ("address",
                          Ada.Strings.Unbounded.To_String (Config.Address))
                       & Stabbypossum_Log.Field ("port", Integer (Port))
                       & Stabbypossum_Log.Field ("reuse-address", "true")
                       & Stabbypossum_Log.Field
                         ("exception",
                          Ada.Exceptions.Exception_Name (Error))
                       & Stabbypossum_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,address,port,reuse-address,exception,retry");
                  abort Ingress_Worker;
                  abort Validation_Worker;
                  abort Tmp_Worker;
                  abort Tarpit_Worker;
                  abort Rate_Worker;
                  abort Scheduling_Worker;
                  for Lane in Stabbypossum_Spool_Helpers.V2_Lane loop
                     abort Deferred_Workers (Lane);
                  end loop;
                  abort Stalled_Worker;
                  abort Sent_Worker;
         abort Delivered_Worker;
         abort Terminal_Worker;
                  abort Spool_Starter;
                  abort Maintenance;
                  abort Queue_Worker;
                  abort Journal_Writer;
                  abort Spool_Watchdog;
         --  Loops of their own: unaborted, the block waits for them and
         --  a SIGTERM ends in Docker's SIGKILL.
         abort Group_Refresh_Worker;
         abort Federated_View_Worker;
         abort Stats_Flusher;
                  raise;
            end;
            Stabbypossum_Log.Info_XULF
              (Context => "app.server",
               Event   => "started",
               Reason  => "startup",
               File    => "src/app/stabbypossum.adb",
               Line    => 799,
               Site    => "xulf-6c65bc0d-8a1b-4eb5-ae12-18dd38053db0",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "bind")
                 & Stabbypossum_Log.Field
                   ("product-token", Stabbypossum_Version.Runtime_Product_Token)
                 & Stabbypossum_Log.Field ("build", Stabbypossum_Version.Build)
                 & Stabbypossum_Log.Field
                   ("address",
                    Ada.Strings.Unbounded.To_String (Config.Address))
                 & Stabbypossum_Log.Field ("port", Integer (Port))
                 & Stabbypossum_Log.Field ("reuse-address", "true")
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,product-token,build,address,port,reuse-address,retry");
         end;

         Stabbypossum_HTTP_Service.Wait (Server);
         Stabbypossum_Log.Info_XULF
           (Context => "app.server",
            Event   => "stopping",
            Reason  => "sigterm",
            File    => "src/app/stabbypossum.adb",
            Line    => 1,
            Site    => "xulf-8e8ebb68-ecac-4bfa-9cd3-6259ffde7652",
            Extra   => Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "retry");
         Stabbypossum_HTTP_Service.Stop (Server);
         Stabbypossum_Log.Info_XULF
           (Context => "app.server",
            Event   => "http-stopped",
            Reason  => "sigterm",
            File    => "src/app/stabbypossum.adb",
            Line    => 1,
            Site    => "xulf-bae805c7-d489-48bc-aa70-a3dbc2f6e0cf",
            Extra   => Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "retry");
         --  Every worker, or the process waits for the ones nobody
         --  named.  Validation_Worker was missing from both lists.
         abort Ingress_Worker;
         abort Validation_Worker;
         abort Tmp_Worker;
         abort Tarpit_Worker;
         abort Rate_Worker;
         abort Scheduling_Worker;
         for Lane in Stabbypossum_Spool_Helpers.V2_Lane loop
            abort Deferred_Workers (Lane);
         end loop;
         abort Stalled_Worker;
         abort Sent_Worker;
         abort Delivered_Worker;
         abort Terminal_Worker;
         abort Spool_Starter;
         abort Maintenance;
                  abort Queue_Worker;
         --  The workers are gone: what they handed is written by now or
         --  never promised to anyone.
         abort Journal_Writer;
         abort Spool_Watchdog;
         --  Loops of their own: unaborted, the block waits for them and
         --  a SIGTERM ends in Docker's SIGKILL.
         abort Group_Refresh_Worker;
         abort Federated_View_Worker;
         abort Stats_Flusher;
         Stabbypossum_Log.Info_XULF
           (Context => "app.server",
            Event   => "workers-aborted",
            Reason  => "sigterm",
            File    => "src/app/stabbypossum.adb",
            Line    => 1,
            Site    => "xulf-ea28ef53-8e59-49e9-97a2-ef84bdcbff24",
            Extra   => Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "retry");
      exception
         when others =>
            abort Ingress_Worker;
            abort Validation_Worker;
            abort Tmp_Worker;
            abort Tarpit_Worker;
            abort Rate_Worker;
            abort Scheduling_Worker;
            for Lane in Stabbypossum_Spool_Helpers.V2_Lane loop
               abort Deferred_Workers (Lane);
            end loop;
            abort Stalled_Worker;
            abort Sent_Worker;
         abort Delivered_Worker;
         abort Terminal_Worker;
            abort Spool_Starter;
            abort Maintenance;
                  abort Queue_Worker;
            abort Journal_Writer;
            abort Spool_Watchdog;
         --  Loops of their own: unaborted, the block waits for them and
         --  a SIGTERM ends in Docker's SIGKILL.
         abort Group_Refresh_Worker;
         abort Federated_View_Worker;
         abort Stats_Flusher;
            raise;
      end;
      Stabbypossum_Log.Info_XULF
           (Context => "app.server",
            Event   => "serve-done",
            Reason  => "sigterm",
            File    => "src/app/stabbypossum.adb",
            Line    => 1,
            Site    => "xulf-f31db7f2-c244-4e62-b3a6-921d302fa904",
            Extra   => Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "retry");
      --  The tasks of the library packages (fetch pools, spool workers)
      --  loop for ever, and the environment task would wait for them
      --  until Docker's SIGKILL: the work is stopped, so the process ends
      --  here.
      GNAT.OS_Lib.OS_Exit (0);
   end Serve;

   function JSON_String_Field
     (Object : Stabbypossum_JSON.Value;
      Name   : String) return String
   is
   begin
      if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (Object, Name)
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Object, Name))
          = Stabbypossum_JSON.String_Value
      then
         return String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Object, Name)));
      end if;

      return "";
   exception
      when others =>
         return "";
   end JSON_String_Field;

   function JSON_Natural_Field
     (Object  : Stabbypossum_JSON.Value;
      Name    : String;
      Default : Natural := 0) return Natural
   is
      use Stabbypossum_JSON;
   begin
      if Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (Object, Name)
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Object, Name))
          = Stabbypossum_JSON.Integer_Value
      then
         return Natural (Integer'(Stabbypossum_JSON.Get (Object, Name)));
      end if;

      return Default;
   exception
      when others =>
         return Default;
   end JSON_Natural_Field;

   function File_Extension (Path : String) return String is
      Name : constant String := Ada.Directories.Simple_Name (Path);
   begin
      return Stabbypossum_Content_Type_Helpers.Extension_From_Last_Dot (Name);
   end File_Extension;

   function Static_Attachment_Name (Path : String) return String is
      Seed : constant String :=
        Ada.Calendar.Formatting.Image
          (Date                  => Ada.Calendar.Clock,
           Include_Time_Fraction => True,
           Time_Zone             => 0)
        & Path;
   begin
      return "post-" & GNAT.MD5.Digest (Seed) & File_Extension (Path);
   end Static_Attachment_Name;

   function Shell_Quote (Value : String) return String is
   begin
      return Stabbypossum_Misc_Format_Helpers.Shell_Quote (Value);
   end Shell_Quote;

   function Editor_Content return String is
      use GNAT.OS_Lib;
      Path : constant String :=
        "/tmp/stabbypossum-"
        & GNAT.MD5.Digest
          (Ada.Calendar.Formatting.Image
             (Date                  => Ada.Calendar.Clock,
             Include_Time_Fraction => True,
             Time_Zone             => 0))
        & ".txt";
      Args : constant Argument_List :=
        [1 => new String'("-c"),
         2 => new String'("$EDITOR " & Shell_Quote (Path))];
      Status : Integer;
   begin
      if not Write_Text_File (Path, "") then
         return "";
      end if;

      Status := Spawn ("/bin/sh", Args);
      if Status /= 0 then
         Stabbypossum_FS.Delete_File (Path);
         return "";
      end if;

      declare
         Content : constant String := Read_File (Path);
      begin
         Stabbypossum_FS.Delete_File (Path);
         return Content;
      end;
   exception
      when others =>
         if Stabbypossum_FS.Exists (Path) then
            Stabbypossum_FS.Delete_File (Path);
         end if;
         return "";
   end Editor_Content;
begin
   if Ada.Command_Line.Argument_Count = 0 then
      Ada.Text_IO.Put_Line ("stabbypossum: Ada port scaffold");
      Ada.Text_IO.Put_Line
        ("usage: stabbypossum --serve [port] [basedir]"
         & " | init [basedir]"
         & " | upgrade <basedir>"
         & " | adduser <basedir> <uid>"
         & " | deluser <basedir> <uid>"
         & " | resetpwd <basedir> <uid>"
         & " | httpd <basedir>"
         & " | state <basedir>"
         & " | queue <basedir> [uid|--all]"
         & " | purge <basedir>"
         & " | poll_hashtag_rss <basedir>"
         & " | update <basedir> <uid>"
         & " | migrate <basedir> <uid>"
         & " | alias <basedir> <uid> <account>"
         & " | ping <basedir> <uid> <actor>"
         & " | follow <basedir> <uid> <actor>"
         & " | unfollow <basedir> <uid> <actor>"
         & " | block|unblock <basedir> <instance_url>"
         & " | limit|unlimit|unmute <basedir> <uid> <actor>"
         & " | muted <basedir> <uid>"
         & " | refresh <basedir> <uid>"
         & " | repair_following <basedir> <uid>"
         & " | lists|list_create|list_remove|list_members"
         & " <basedir> <uid> <name>"
         & " | list_add|list_del <basedir> <uid> <name> <actor>"
         & " | pin|unpin|bookmark|unbookmark <basedir> <uid> <url>"
         & " | like|unlike <basedir> <uid> <url>"
         & " | emoji-react|emoji-unreact <basedir> <uid> <url> <emoji>"
         & " | boost|announce <basedir> <uid> <url>"
         & " | assist <basedir> <uid> <url>"
         & " | unboost <basedir> <uid> <url>"
         & " | question <basedir> <uid> <option;option;...>"
         & " | note <basedir> <uid> <content|- > [-r url] [-d YYYYmmddHHMMSS]"
         & " | request <basedir> <uid> <url>"
         & " | webfinger <basedir> <account>"
         & " | webfinger_s <basedir> <uid> <account>"
         & " | insert <basedir> <uid> <url>"
         & " | request2 <basedir> <uid> <url>"
         & " | actor <basedir> [uid] <url>"
         & " | collect_replies <basedir> <uid> <url>"
         & " | collect_outbox <basedir> <uid> <actor>"
         & " | import_csv <basedir> <uid>"
         & " | import_list <basedir> <uid> <file>"
         & " | import_block_list <basedir> <uid> <file>"
         & " | verify_links <basedir> <uid>"
         & " | timeline <basedir> <uid>"
         & " | top_ten <basedir> <uid> [N]"
         & " | export_posts <basedir> <uid>"
         & " | export_csv <basedir> <uid>"
         & " | s2s-headers <basedir> <uid> <method> <url> [body]"
         & " | s2s-headers-rfc9421 <basedir> <uid> <method> <url> [body]"
         & " | s2s-check-signature <basedir> <uid> <req-json-file>"
         & " | --version");
      return;
   end if;

   --  All one-shot commands which can touch the durable spool cross one
   --  shared barrier before command dispatch.  In particular, multi-publish
   --  commands such as note and question cannot leave their first child
   --  durable and then fail their second child merely because ACTIVE had not
   --  yet been established in this process.
   if Command_Basedir /= ""
     and then Stabbypossum_CLI_Spool_Boundary.Requires_Activation
       (Ada.Command_Line.Argument (1))
   then
      declare
         use type Stabbypossum_CLI_Spool_Boundary.Boundary_Status;
         Boundary : Stabbypossum_CLI_Spool_Boundary.Boundary_Status;
      begin
         Stabbypossum_Log.Initialize (False);
         Stabbypossum_CLI_Spool_Boundary.Prepare
           (Command => Ada.Command_Line.Argument (1),
            Base    => Command_Basedir,
            Status  => Boundary);
         if Boundary /= Stabbypossum_CLI_Spool_Boundary.Activation_Ready then
            Ada.Text_IO.Put_Line
              ("stabbypossum: spool-v2 activation failed before command '"
               & Ada.Command_Line.Argument (1) & "'");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
      end;
   end if;

   if Ada.Command_Line.Argument (1) = "--version" then
      Ada.Text_IO.Put_Line (Stabbypossum_Version.Runtime_Product_Token);
   elsif Ada.Command_Line.Argument (1) = "init" then
      declare
         Basedir : constant String :=
           (if Ada.Command_Line.Argument_Count >= 2
            then Ada.Command_Line.Argument (2)
            else Read_Prompt ("Base directory"));
         Address : constant String :=
           Read_Prompt
             ("Network address or full path to unix socket", "127.0.0.1");
         Is_Unix_Socket : constant Boolean :=
           Address /= "" and then Address (Address'First) = '/';
         Port : constant Natural :=
           (if Is_Unix_Socket
            then 0
            else Parse_Natural_Default
              (Read_Prompt ("Network port", "8001"), 8001));
         Host : constant String := Read_Prompt ("Host name");
         Prefix : constant String := Read_Prompt ("URL prefix");
         Admin_Email : constant String :=
           Read_Prompt ("Admin email address (optional)");
      begin
         if Basedir = "" or else Host = "" then
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Stabbypossum_FS.Exists (Basedir) then
            Ada.Text_IO.Put_Line
              ("ERROR: directory '" & Basedir & "' must not exist.");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Stabbypossum_Storage.Initialize_Server
           (Basedir, Address, Port, Host, Prefix, Admin_Email)
         then
            Ada.Text_IO.Put_Line ("Done.");
            Ada.Text_IO.New_Line;
            Ada.Text_IO.Put_Line
              ("Wanted web UI language files (.po) must be copied manually to "
               & Ada.Directories.Compose (Basedir, "lang"));
         else
            Ada.Text_IO.Put_Line
              ("ERROR: cannot create directory '" & Basedir & "'");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "adduser" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum adduser <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         Password : Stabbypossum_Storage.Text;
      begin
         Stabbypossum_Log.Initialize (Config.Debug);

         if Stabbypossum_Storage.Create_User
           (Config, Command_Arg (1), Password)
         then
            Ada.Text_IO.Put_Line
              ("User password is "
               & Ada.Strings.Unbounded.To_String (Password));
         else
            Ada.Text_IO.Put_Line ("stabbypossum: cannot create user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "upgrade" then
      if Command_Basedir = "" then
         Ada.Text_IO.Put_Line ("usage: stabbypossum upgrade <basedir>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Error : Stabbypossum_Storage.Text;
      begin
         if Stabbypossum_Storage.Upgrade_Server
           (Command_Basedir, Error)
         then
            Ada.Text_IO.Put_Line ("OK");
         else
            Ada.Text_IO.Put_Line (Ada.Strings.Unbounded.To_String (Error));
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "deluser" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum deluser <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         UID    : constant String := Command_Arg (1);
      begin
         Stabbypossum_Log.Initialize (False);
         --  One way to remove an account, shared with the panel that
         --  offers the same button.  Two copies of this would be two
         --  answers to what deletion means.
         if not Stabbypossum_Queue.Delete_Local_User (Config, UID) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot delete '" & UID & "'");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "resetpwd" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum resetpwd <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         UID      : constant String := Command_Arg (1);
         User     : Stabbypossum_Storage.User;
         Password : Stabbypossum_Storage.Text;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User (Config, UID, User) then
            Ada.Text_IO.Put_Line ("invalid user '" & UID & "'");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Stabbypossum_Storage.Reset_Password (User, Password) then
            Ada.Text_IO.Put_Line
              ("New password for user "
               & UID
               & " is "
               & Ada.Strings.Unbounded.To_String (Password));
         else
            Ada.Text_IO.Put_Line
              ("ERROR: cannot write to "
               & Ada.Directories.Compose
                 (Ada.Strings.Unbounded.To_String (User.Basedir),
                  "user.json"));
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "queue" then
      if Command_Basedir = "" then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum queue <basedir> [uid|--all]");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         Count : Natural;
      begin
         Stabbypossum_Log.Initialize (Config.Debug);

         if Command_Arg_Count >= 1
           and then Command_Arg (1) = "--all"
         then
            Count := Stabbypossum_Queue.Process_All (Config);
         elsif Command_Arg_Count >= 1 then
            Count := Stabbypossum_Queue.Process_User
              (Config, Command_Arg (1));
         else
            Count := Stabbypossum_Queue.Process_Global (Config);
         end if;

         Ada.Text_IO.Put_Line ("processed " & Image (Count));
      end;
   elsif Ada.Command_Line.Argument (1) = "purge" then
      if Command_Basedir = "" then
         Ada.Text_IO.Put_Line ("usage: stabbypossum purge <basedir>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Spool_Retention.Purge_Folder
           (Config, Stabbypossum_Spool_Helpers.V2_Terminal,
            Config.Spool_Terminal_Retention_Days)
         then
            Ada.Text_IO.Put_Line
              ("stabbypossum: cannot purge terminal spool jobs");
         end if;
         if not Stabbypossum_Storage.Purge_All (Config) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot purge storage");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "poll_hashtag_rss" then
      if Command_Basedir = "" then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum poll_hashtag_rss <basedir>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
      begin
         Stabbypossum_Log.Initialize (False);
         Stabbypossum_Queue.RSS_Poll_Hashtags (Config);
      end;
   elsif Ada.Command_Line.Argument (1) = "update" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum update <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Enqueue_Actor_Update (Config, User) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot enqueue actor update");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "migrate" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum migrate <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Migrate_Account (Config, User) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot migrate account");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "alias" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum alias <basedir> <uid> <account>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Updated_User : Stabbypossum_Storage.User;
         Raw : constant String := Command_Arg (2);
         Actor : Stabbypossum_Storage.Text;
         UID : Stabbypossum_Storage.Text;
         Status : Integer := 200;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Raw = "" then
            Actor := Ada.Strings.Unbounded.Null_Unbounded_String;
         else
            Status := Stabbypossum_S2S_HTTP.Webfinger_Request
              (Config, Raw, Actor, UID);
         end if;

         if Status < 200 or else Status > 299 then
            Ada.Text_IO.Put_Line
              ("Webfinger error for " & Raw & " "
               & Ada.Strings.Fixed.Trim
                 (Integer'Image (Status), Ada.Strings.Left));
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Ada.Strings.Unbounded.To_String (Actor)
           = Ada.Strings.Unbounded.To_String (User.Actor)
         then
            Ada.Text_IO.Put_Line ("You can't be your own alias");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Storage.Set_User_Alias
           (User, Ada.Strings.Unbounded.To_String (Actor), Raw)
           or else not Stabbypossum_Storage.Open_User
             (Config, Command_Arg (1), Updated_User)
           or else not Stabbypossum_Queue.Enqueue_Actor_Update
             (Config, Updated_User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot set alias");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "ping" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum ping <basedir> <uid> <actor>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Ping_Actor
           (Config, User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot ping actor");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "follow" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum follow <basedir> <uid> <actor>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Follow_Actor
           (Config, User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot follow actor");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "unfollow" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum unfollow <basedir> <uid> <actor>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Unfollow_Actor
           (Config, User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot unfollow actor");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "block"
     or else Ada.Command_Line.Argument (1) = "unblock"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum block|unblock <basedir> <instance_url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         Instance : constant String := Command_Arg (1);
         Ret : Integer;
      begin
         Stabbypossum_Log.Initialize (False);

         if Ada.Command_Line.Argument (1) = "block" then
            Ret := Stabbypossum_Storage.Instance_Block (Config, Instance);
            if Ret >= 0 then
               --  Total, like the nuke it is: nothing from there is
               --  taken in any more, and nothing here still claims a
               --  relationship with it.
               Stabbypossum_Queue.Sever_Instance_Follows
                 (Config,
                  Stabbypossum_URL_Helpers.Normalize_Host
                    (Stabbypossum_URL_Helpers.Hostname_From_URL (Instance)));
            end if;
            if Ret < 0 then
               Ada.Text_IO.Put_Line
                 ("Error blocking instance " & Instance & ": "
                  & Integer'Image (Ret));
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         else
            Ret := Stabbypossum_Storage.Instance_Unblock (Config, Instance);
            if Ret < 0 then
               Ada.Text_IO.Put_Line
                 ("Error unblocking instance " & Instance & ": "
                  & Integer'Image (Ret));
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "limit"
     or else Ada.Command_Line.Argument (1) = "unlimit"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum limit|unlimit <basedir> <uid> <actor>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Actor : constant String := Command_Arg (2);
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Storage.Is_Following (User, Actor) then
            Ada.Text_IO.Put_Line ("actor " & Actor & " is not being followed");
         elsif Ada.Command_Line.Argument (1) = "limit" then
            --  Hiding boosts went with the five flags: limit is a mute.
            if not Stabbypossum_Storage.Mute_Actor (User, Actor, "hand") then
               Ada.Text_IO.Put_Line ("stabbypossum: cannot limit actor");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         elsif not Stabbypossum_Storage.Unmute_Actor (User, Actor) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot unlimit actor");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "unmute" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum unmute <basedir> <uid> <actor>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Actor : constant String := Command_Arg (2);
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Stabbypossum_Storage.Is_Muted (User, Actor) then
            if Stabbypossum_Storage.Unmute_Actor (User, Actor) then
               Ada.Text_IO.Put_Line (Actor & " unmuted");
            else
               Ada.Text_IO.Put_Line ("stabbypossum: cannot unmute actor");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         else
            Ada.Text_IO.Put_Line (Actor & " actor is not muted");
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "muted" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum muted <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         use Stabbypossum_JSON;
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         declare
            List : constant Stabbypossum_JSON.Value := Stabbypossum_Storage.Muted_List (User);
         begin
            for Index in 1 .. Length (List) loop
               declare
                  Item : constant Stabbypossum_JSON.Value := Get (List, Index);
               begin
                  if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
                     Ada.Text_IO.Put_Line (String'(Stabbypossum_JSON.Get (Item)));
                  end if;
               end;
            end loop;
         end;
      end;
   elsif Ada.Command_Line.Argument (1) = "refresh" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum refresh <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         use Stabbypossum_JSON;
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;

         procedure Refresh_Cache (Cache_Name : String) is
            Items : constant Stabbypossum_JSON.Value :=
              Stabbypossum_Storage.Contact_List (User, Cache_Name);
         begin
            for Index in 1 .. Length (Items) loop
               declare
                  Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
               begin
                  if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                    and then not Stabbypossum_Storage.Enqueue_Actor_Refresh
                      (User, String'(Stabbypossum_JSON.Get (Item)), 0)
                  then
                     Ada.Command_Line.Set_Exit_Status
                       (Ada.Command_Line.Failure);
                  end if;
               end;
            end loop;
         end Refresh_Cache;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         Refresh_Cache ("followers");
         Refresh_Cache ("following");
      end;
   elsif Ada.Command_Line.Argument (1) = "repair_following" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum repair_following <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Repair_Following (Config, User) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot repair following");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "lists"
     or else Ada.Command_Line.Argument (1) = "list_create"
     or else Ada.Command_Line.Argument (1) = "list_remove"
     or else Ada.Command_Line.Argument (1) = "list_members"
     or else Ada.Command_Line.Argument (1) = "list_add"
     or else Ada.Command_Line.Argument (1) = "list_del"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 1
        or else (Ada.Command_Line.Argument (1) /= "lists"
                 and then Command_Arg_Count < 2)
        or else ((Ada.Command_Line.Argument (1) = "list_add"
                  or else Ada.Command_Line.Argument (1) = "list_del")
                 and then Command_Arg_Count < 3)
      then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum lists <basedir> <uid> | "
            & "list_create|list_remove|list_members <basedir> <uid> <name> | "
            & "list_add|list_del <basedir> <uid> <name> <actor>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         use Stabbypossum_JSON;
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Command : constant String := Ada.Command_Line.Argument (1);
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Command = "lists" then
            declare
               Items : constant Stabbypossum_JSON.Value := Stabbypossum_Storage.Lists (User);
            begin
               for Index in 1 .. Length (Items) loop
                  declare
                     Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
                  begin
                     Ada.Text_IO.Put_Line
                       (JSON_String_Field (Item, "name") & " ("
                        & JSON_String_Field (Item, "id") & ")");
                  end;
               end loop;
            end;
         else
            declare
               Name : constant String := Command_Arg (2);
               List_ID : constant String :=
                 Stabbypossum_Storage.List_Find (User, Name);
            begin
               if Command = "list_create" then
                  if List_ID = "" then
                     declare
                        New_ID : constant String :=
                          Stabbypossum_Storage.List_Create (User, Name);
                     begin
                        Ada.Text_IO.Put_Line
                          ("New list named '" & Name & "' created ("
                           & New_ID & ")");
                     end;
                  else
                     Ada.Text_IO.Put_Line
                       ("A list named '" & Name & "' already exist");
                  end if;
               elsif List_ID = "" then
                  Ada.Text_IO.Put_Line
                    ("Cannot find a list named '" & Name & "'");
               elsif Command = "list_remove" then
                  if Stabbypossum_Storage.List_Remove (User, List_ID) then
                     Ada.Text_IO.Put_Line
                       ("List '" & Name & "' (" & List_ID & ") deleted");
                  else
                     Ada.Command_Line.Set_Exit_Status
                       (Ada.Command_Line.Failure);
                  end if;
               elsif Command = "list_members" then
                  declare
                     Members : constant Stabbypossum_JSON.Value :=
                       Stabbypossum_Storage.List_Members (User, List_ID);
                  begin
                     for Index in 1 .. Length (Members) loop
                        declare
                           MD5 : constant Stabbypossum_JSON.Value := Get (Members, Index);
                           Actor : Stabbypossum_JSON.Value;
                        begin
                           if Stabbypossum_JSON.Kind (MD5) = Stabbypossum_JSON.String_Value
                             and then Stabbypossum_Storage.Get_Object_By_MD5
                               (Config, String'(Stabbypossum_JSON.Get (MD5)), Actor)
                           then
                              Ada.Text_IO.Put_Line
                                (JSON_String_Field (Actor, "id") & " ("
                                 & JSON_String_Field
                                   (Actor, "preferredUsername") & ")");
                           end if;
                        end;
                     end loop;
                  end;
               elsif Command = "list_add" then
                  declare
                     Account : constant String := Command_Arg (3);
                     Actor : Stabbypossum_Storage.Text;
                     UID : Stabbypossum_Storage.Text;
                     Status : constant Integer :=
                       Stabbypossum_S2S_HTTP.Webfinger_Request
                         (Config, Account, Actor, UID);
                  begin
                     if Status >= 200
                       and then Status <= 299
                       and then Ada.Strings.Unbounded.To_String (Actor) /= ""
                       and then Stabbypossum_Storage.List_Add_Member
                         (User, List_ID,
                          Ada.Strings.Unbounded.To_String (Actor))
                     then
                        Ada.Text_IO.Put_Line
                          ("Actor "
                           & Ada.Strings.Unbounded.To_String (Actor)
                           & " (" & Ada.Strings.Unbounded.To_String (UID)
                           & ") added to list '" & Name & "' ("
                           & List_ID & ")");
                     else
                        Ada.Text_IO.Put_Line
                          ("Cannot resolve account '" & Account & "'");
                     end if;
                  end;
               elsif Command = "list_del" then
                  declare
                     Actor : constant String := Command_Arg (3);
                  begin
                     if Stabbypossum_Storage.List_Delete_Member
                       (User, List_ID, Actor)
                     then
                        Ada.Text_IO.Put_Line
                          ("Actor " & Actor & " deleted from list '"
                           & Name & "' (" & List_ID & ")");
                     else
                        Ada.Command_Line.Set_Exit_Status
                          (Ada.Command_Line.Failure);
                     end if;
                  end;
               end if;
            end;
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "pin"
     or else Ada.Command_Line.Argument (1) = "unpin"
     or else Ada.Command_Line.Argument (1) = "bookmark"
     or else Ada.Command_Line.Argument (1) = "unbookmark"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum pin|unpin|bookmark|unbookmark"
            & " <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         ID : constant String := Command_Arg (2);
         OK : Boolean := False;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Ada.Command_Line.Argument (1) = "pin" then
            OK := Stabbypossum_Storage.Pin_Object (Config, User, ID);
         elsif Ada.Command_Line.Argument (1) = "unpin" then
            OK := Stabbypossum_Storage.Unpin_Object (User, ID);
         elsif Ada.Command_Line.Argument (1) = "bookmark" then
            OK := Stabbypossum_Storage.Bookmark_Object (Config, User, ID);
         else
            OK := Stabbypossum_Storage.Unbookmark_Object (User, ID);
         end if;

         if not OK then
            declare
               Command : constant String := Ada.Command_Line.Argument (1);
               Action : constant String :=
                 (if Command = "pin" then "pinning"
                  elsif Command = "unpin" then "unpinning"
                  elsif Command = "bookmark" then "bookmarking"
                  else "unbookmarking");
            begin
               Ada.Text_IO.Put_Line ("error " & Action & " " & ID & " -1");
            end;
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "like"
     or else Ada.Command_Line.Argument (1) = "unlike"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum like|unlike <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Ada.Command_Line.Argument (1) = "like" then
            if not Stabbypossum_Queue.Like_Object
              (Config, User, Command_Arg (2))
            then
               Ada.Text_IO.Put_Line ("stabbypossum: cannot like object");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         elsif not Stabbypossum_Queue.Unlike_Object
           (Config, User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot unlike object");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "emoji-react"
     or else Ada.Command_Line.Argument (1) = "emoji-unreact"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 3 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum emoji-react|emoji-unreact"
            & " <basedir> <uid> <url> <emoji>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if Ada.Command_Line.Argument (1) = "emoji-react" then
            if not Stabbypossum_Queue.Emoji_React_Object
              (Config, User, Command_Arg (2), Command_Arg (3))
            then
               Ada.Text_IO.Put_Line ("stabbypossum: cannot emoji-react object");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         elsif not Stabbypossum_Queue.Emoji_Unreact_Object
           (Config, User, Command_Arg (2), Command_Arg (3))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot emoji-unreact object");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "boost"
     or else Ada.Command_Line.Argument (1) = "announce"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum boost|announce <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Boost_Object
           (Config, User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot boost object");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "assist" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum assist <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Assist_Object
           (Config, User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot assist object");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "unboost" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum unboost <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Unboost_Object
           (Config, User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot unboost object");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "question" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum question <basedir> <uid> <option;option;...>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Question_Command
           (Config, User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot enqueue question");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "note"
     or else Ada.Command_Line.Argument (1) = "note_unlisted"
     or else Ada.Command_Line.Argument (1) = "note_mention"
     or else Ada.Command_Line.Argument (1) = "note_followers"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum note <basedir> <uid> <content|- >"
            & " [-r url] [-d YYYYmmddHHMMSS]");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Content : constant String :=
           (if Command_Arg (2) = "-"
            then Read_Stdin
            elsif Command_Arg (2) = "-e"
            then Editor_Content
            else Command_Arg (2));
         In_Reply_To : Ada.Strings.Unbounded.Unbounded_String;
         Published : Ada.Strings.Unbounded.Unbounded_String;
         Attachments : Ada.Strings.Unbounded.Unbounded_String;
         Arg : Natural := 3;
         Scope : constant String :=
           (if Ada.Command_Line.Argument (1) = "note_unlisted"
            then "unlisted"
            elsif Ada.Command_Line.Argument (1) = "note_mention"
            then "mentioned"
            elsif Ada.Command_Line.Argument (1) = "note_followers"
            then "followers"
            else "public");
         Lang : constant String :=
           (if Ada.Environment_Variables.Exists ("LANG")
            then Ada.Environment_Variables.Value ("LANG")
            else "");
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         while Arg <= Command_Arg_Count loop
            if Command_Arg (Arg) = "-r"
              and then Arg < Command_Arg_Count
            then
               Arg := Arg + 1;
               In_Reply_To :=
                 Ada.Strings.Unbounded.To_Unbounded_String
                   (Command_Arg (Arg));
            elsif Command_Arg (Arg) = "-d"
              and then Arg < Command_Arg_Count
            then
               Arg := Arg + 1;
               declare
                  ISO : constant String :=
                    Scheduled_Date (Command_Arg (Arg));
               begin
                  if ISO = "" then
                     Ada.Text_IO.Put_Line
                       ("Invalid scheduled date format"
                        & " (must be YYYYmmddHHMMSS)");
                     Ada.Command_Line.Set_Exit_Status
                       (Ada.Command_Line.Failure);
                     return;
                  end if;

                  Published :=
                    Ada.Strings.Unbounded.To_Unbounded_String (ISO);
               end;
            else
               declare
                  Source_Path : constant String := Command_Arg (Arg);
               begin
                  if Stabbypossum_FS.Exists (Source_Path) then
                     declare
                        Name : constant String :=
                          Static_Attachment_Name (Source_Path);
                     begin
                        if Stabbypossum_Storage.Store_Static_File
                          (User, Source_Path, Name)
                        then
                           Ada.Strings.Unbounded.Append
                             (Attachments,
                              Ada.Strings.Unbounded.To_String (User.Actor)
                              & "/s/" & Name & ASCII.LF);
                        else
                           Ada.Text_IO.Put_Line
                             ("Error opening '" & Source_Path
                              & "' as attachment");
                        end if;
                     end;
                  else
                     Ada.Text_IO.Put_Line
                       ("Error opening '" & Source_Path & "' as attachment");
                  end if;
               end;
            end if;

            Arg := Arg + 1;
         end loop;

         if Content = "" then
            Ada.Text_IO.Put_Line ("Nothing to send");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Note_Command
           (Config,
            User,
            Content,
            Scope,
            Ada.Strings.Unbounded.To_String (In_Reply_To),
            Ada.Strings.Unbounded.To_String (Published),
            Lang,
            Ada.Strings.Unbounded.To_String (Attachments))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot enqueue note");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "request" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum request <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Data : Stabbypossum_JSON.Value;
         Status : Integer;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
           (Config, User, Command_Arg (2), Data);

         Ada.Text_IO.Put_Line
           ("status: "
            & Ada.Strings.Fixed.Trim
              (Integer'Image (Status), Ada.Strings.Left));

         if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Null_Value then
            Ada.Text_IO.Put_Line
              (Stabbypossum_JSON.Write (Data));
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "webfinger" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum webfinger <basedir> <account>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         Actor : Stabbypossum_Storage.Text;
         UID : Stabbypossum_Storage.Text;
         Status : Integer;
      begin
         Status := Stabbypossum_S2S_HTTP.Webfinger_Request
           (Config, Command_Arg (1), Actor, UID);

         Ada.Text_IO.Put_Line
           ("status: "
            & Ada.Strings.Fixed.Trim
              (Integer'Image (Status), Ada.Strings.Left));

         if Ada.Strings.Unbounded.To_String (Actor) /= "" then
            Ada.Text_IO.Put_Line
              ("actor: " & Ada.Strings.Unbounded.To_String (Actor));
         end if;

         if Ada.Strings.Unbounded.To_String (UID) /= "" then
            Ada.Text_IO.Put_Line
              ("uid: " & Ada.Strings.Unbounded.To_String (UID));
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "webfinger_s" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum webfinger_s <basedir> <uid> <account>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Actor : Stabbypossum_Storage.Text;
         UID : Stabbypossum_Storage.Text;
         Status : Integer;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         Status := Stabbypossum_S2S_HTTP.Webfinger_Request_Signed
           (Config, User, Command_Arg (2), Actor, UID);

         Ada.Text_IO.Put_Line ("status:" & Integer'Image (Status));
         if Ada.Strings.Unbounded.To_String (Actor) /= "" then
            Ada.Text_IO.Put_Line
              ("actor: " & Ada.Strings.Unbounded.To_String (Actor));
         end if;
         if Ada.Strings.Unbounded.To_String (UID) /= "" then
            Ada.Text_IO.Put_Line
              ("uid: " & Ada.Strings.Unbounded.To_String (UID));
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "insert" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum insert <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Data : Stabbypossum_JSON.Value;
         Status : Integer;
         URL : constant String := Command_Arg (2);
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
           (Config, User, URL, Data);

         Ada.Text_IO.Put_Line
           ("status: "
            & Ada.Strings.Fixed.Trim
              (Integer'Image (Status), Ada.Strings.Left));

         if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Null_Value then
            Ada.Text_IO.Put_Line
              (Stabbypossum_JSON.Write (Data));

            declare
               Atto : constant String :=
                 (if Stabbypossum_JSON.Kind (Data) = Stabbypossum_JSON.Object_Value
                    and then Stabbypossum_JSON.Has_Field (Data, "attributedTo")
                    and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "attributedTo")) =
                      Stabbypossum_JSON.String_Value
                  then String'(Stabbypossum_JSON.Get (Data, "attributedTo"))
                  else "");
            begin
               if Atto /= "" then
                  if not Stabbypossum_Storage.Enqueue_Actor_Refresh
                    (User, Atto)
                  then
                     Ada.Text_IO.Put_Line
                       ("stabbypossum: cannot enqueue actor refresh");
                     Ada.Command_Line.Set_Exit_Status
                       (Ada.Command_Line.Failure);
                  end if;
               end if;
            end;

            if Stabbypossum_Storage.Timeline_Object_Exists (User, URL) then
               Ada.Text_IO.Put_Line ("Post " & URL & " already here");
            elsif not Stabbypossum_Storage.Add_Timeline_Object
              (Config, User, URL, Data)
            then
               Ada.Text_IO.Put_Line ("stabbypossum: cannot insert object");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            elsif not Stabbypossum_Storage.Enqueue_Object_Request
              (User, URL, Deliver_Home => True)
            then
               Ada.Text_IO.Put_Line
                 ("stabbypossum: cannot enqueue inserted object delivery");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "request2" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum request2 <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Storage.Enqueue_Object_Request
           (User, Command_Arg (2), 2)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot enqueue object request");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "actor" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum actor <basedir> [uid] <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         Data : Stabbypossum_JSON.Value;
         Status : Integer;
      begin
         Stabbypossum_Log.Initialize (False);

         if Command_Arg_Count = 1 then
            Status := Stabbypossum_S2S_HTTP.Actor_Request_Unsigned
              (Config, Command_Arg (1), Data);
         else
            declare
               User : Stabbypossum_Storage.User;
            begin
               if not Stabbypossum_Storage.Open_User
                 (Config, Command_Arg (1), User)
               then
                  Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                  return;
               end if;

               Status := Stabbypossum_S2S_HTTP.Actor_Request
                 (Config, User, Command_Arg (2), Data);
            end;
         end if;

         Ada.Text_IO.Put_Line
           ("status: "
            & Ada.Strings.Fixed.Trim
              (Integer'Image (Status), Ada.Strings.Left));

         if Status >= 200 and then Status <= 299 then
            Ada.Text_IO.Put_Line
              (Stabbypossum_JSON.Write (Data));
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "collect_replies" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum collect_replies <basedir> <uid> <url>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Storage.Enqueue_Collect_Replies
           (User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot enqueue collect_replies");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "collect_outbox" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum collect_outbox <basedir> <uid> <actor>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Storage.Enqueue_Collect_Outbox
           (User, Command_Arg (2))
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot enqueue collect_outbox");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "import_csv" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum import_csv <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;

         function Import_Path (Name : String) return String is
         begin
            return Ada.Directories.Compose
              (Ada.Directories.Compose
                 (Ada.Strings.Unbounded.To_String (User.Basedir), "import"),
               Name);
         end Import_Path;

         function CSV_Field (Line : String; Number : Positive) return String is
           (if Line'Last < Positive'Last
            then Stabbypossum_Account_Import_Helpers.Field (Line, Number)
            else "");

         function Resolve_Account
           (Account : String;
            Actor   : out Stabbypossum_Storage.Text) return Boolean
         is
            UID : Stabbypossum_Storage.Text;
            Status : constant Integer :=
              Stabbypossum_S2S_HTTP.Webfinger_Request
                (Config, Account, Actor, UID);
         begin
            return Status >= 200
              and then Status <= 299
              and then Ada.Strings.Unbounded.To_String (Actor) /= "";
         end Resolve_Account;

         --  The account lists go through the same jobs as an upload from
         --  the settings page: queued here, run by the server.
         procedure Import_Account_List
           (Kind      : Stabbypossum_Account_Lists.List_Kind;
            File_Name : String)
         is
            use type Stabbypossum_Account_Lists.Start_Status;
            Path : constant String := Import_Path (File_Name);
         begin
            if not Stabbypossum_FS.Exists (Path) then
               return;
            end if;
            if Stabbypossum_Account_Lists.Start_Import (User, Kind, Path)
              /= Stabbypossum_Account_Lists.Started
            then
               Ada.Text_IO.Put_Line ("stabbypossum: cannot import " & File_Name);
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         end Import_Account_List;

         procedure Import_Lists is
            Path : constant String := Import_Path ("lists.csv");
            Lines : constant String :=
              Ada.Strings.Unbounded.To_String (Read_Text_Lines (Path));
            First : Natural := Lines'First;
         begin
            if not Stabbypossum_FS.Exists (Path) then
               Stabbypossum_Log.Debug_XULF
                 (Context => "app.import",
                  Event   => "file-missing",
                  Reason  => "lists",
                  File    => Path,
                  Line    => 2554,
                  Site    => "xulf-1955050d-33f7-443c-a275-7a882a403f36",
                  Extra   => Stabbypossum_Log.Field ("path", Path),
                  Required_Fields => "path");
               return;
            end if;

            while Lines /= "" and then First <= Lines'Last loop
               declare
                  Stop : constant Natural :=
                    Ada.Strings.Fixed.Index
                      (Source  => Lines,
                       Pattern => String'(1 => ASCII.LF),
                       From    => First);
                  Last : constant Natural :=
                    (if Stop = 0 then Lines'Last else Stop - 1);
                  Line : constant String :=
                    (if Last >= First then Lines (First .. Last) else "");
                  List_Name : constant String := CSV_Field (Line, 1);
                  Account   : constant String := CSV_Field (Line, 2);
               begin
                  if List_Name /= "" and then Account /= "" then
                     declare
                        List_ID : constant String :=
                          Stabbypossum_Storage.List_Create (User, List_Name);
                        Actor : Stabbypossum_Storage.Text;
                     begin
                        if List_ID /= ""
                          and then Resolve_Account (Account, Actor)
                        then
                           declare
                              Actor_URL : constant String :=
                                Ada.Strings.Unbounded.To_String (Actor);
                           begin

                              if not Stabbypossum_Storage.List_Add_Member
                                (User, List_ID, Actor_URL)
                              then
                                 Ada.Command_Line.Set_Exit_Status
                                   (Ada.Command_Line.Failure);
                              elsif not Stabbypossum_Storage.Is_Following
                                (User, Actor_URL)
                                and then not Stabbypossum_Queue.Follow_Actor
                                  (Config, User, Actor_URL)
                              then
                                 Ada.Command_Line.Set_Exit_Status
                                   (Ada.Command_Line.Failure);
                              end if;
                           end;
                        end if;
                     end;
                  end if;

                  exit when Stop = 0;
                  First := Stop + 1;
               end;
            end loop;
         exception
            when others =>
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end Import_Lists;

         procedure Import_Bookmarks is
            Path : constant String := Import_Path ("bookmarks.csv");
            Lines : constant String :=
              Ada.Strings.Unbounded.To_String (Read_Text_Lines (Path));
            First : Natural := Lines'First;
         begin
            if not Stabbypossum_FS.Exists (Path) then
               Stabbypossum_Log.Debug_XULF
                 (Context => "app.import",
                  Event   => "file-missing",
                  Reason  => "bookmarks",
                  File    => Path,
                  Line    => 2627,
                  Site    => "xulf-10c1c048-3215-4e45-ac0b-62f1dfc0c8f7",
                  Extra   => Stabbypossum_Log.Field ("path", Path),
                  Required_Fields => "path");
               return;
            end if;

            while Lines /= "" and then First <= Lines'Last loop
               declare
                  Stop : constant Natural :=
                    Ada.Strings.Fixed.Index
                      (Source  => Lines,
                       Pattern => String'(1 => ASCII.LF),
                       From    => First);
                  Last : constant Natural :=
                    (if Stop = 0 then Lines'Last else Stop - 1);
                  URL : constant String :=
                    (if Last >= First then Lines (First .. Last) else "");
                  Object : Stabbypossum_JSON.Value;
                  Status : Integer := 200;
               begin
                  if URL /= "" then
                     if not Stabbypossum_Storage.Get_Object
                       (Config, URL, Object)
                     then
                        Status := Stabbypossum_S2S_HTTP.ActivityPub_Request
                          (Config, User, URL, Object);
                     end if;

                     if Status >= 200
                       and then Status <= 299
                       and then Stabbypossum_JSON.Kind (Object) =
                         Stabbypossum_JSON.Object_Value
                     then
                        declare
                           Atto : constant String :=
                             (if JSON_String_Field
                                   (Object, "attributedTo") /= ""
                              then JSON_String_Field (Object, "attributedTo")
                              else JSON_String_Field (Object, "actor"));
                        begin
                           if Atto /= "" then
                              declare
                                 Ignored : constant Boolean :=
                                   Stabbypossum_Storage.Enqueue_Actor_Refresh
                                     (User, Atto);
                              begin
                                 null;
                              end;
                           end if;
                        end;

                        if Stabbypossum_Storage.Timeline_Object_Exists
                             (User, URL)
                          or else Stabbypossum_Storage.Add_Timeline_Object
                            (Config, User, URL, Object)
                        then
                           if not Stabbypossum_Storage.Bookmark_Object
                             (Config, User, URL)
                             or else not Stabbypossum_Storage.Enqueue_Object_Request
                               (User, URL, Deliver_Home => True)
                           then
                              Stabbypossum_Log.Error_XULF
                                (Context => "app.import",
                                 Event => "bookmark-incomplete",
                                 Reason => "bookmark-or-delivery-publication-failed",
                                 File => "src/app/stabbypossum.adb",
                                 Line => 1,
                                 Site => "xulf-1b024aa2-c897-42bb-b941-a1222dd4d806",
                                 Extra =>
                                   Stabbypossum_Log.Field
                                     ("uid", Ada.Strings.Unbounded.To_String (User.UID))
                                   & Stabbypossum_Log.Field ("object-id", URL)
                                   & Stabbypossum_Log.Field ("retry", "false"));
                              Ada.Command_Line.Set_Exit_Status
                                (Ada.Command_Line.Failure);
                           end if;
                        end if;
                     end if;
                  end if;

                  exit when Stop = 0;
                  First := Stop + 1;
               end;
            end loop;
         exception
            when others =>
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end Import_Bookmarks;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         Import_Account_List
           (Stabbypossum_Account_Lists.Blocked, "blocked_accounts.csv");
         Import_Account_List
           (Stabbypossum_Account_Lists.Muted, "muted_accounts.csv");
         Import_Account_List
           (Stabbypossum_Account_Lists.Following, "following_accounts.csv");
         Import_Lists;
         Import_Bookmarks;
      end;
   elsif Ada.Command_Line.Argument (1) = "import_list" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum import_list <basedir> <uid> <file>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Name : constant String :=
           Ada.Directories.Simple_Name (Command_Arg (2));
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         declare
            Import_Path : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose
                   (Ada.Strings.Unbounded.To_String (User.Basedir), "import"),
                 Name);
            Lines : constant String :=
              Ada.Strings.Unbounded.To_String (Read_Text_Lines (Import_Path));
            First : Natural := Lines'First;
         begin
            if not Stabbypossum_FS.Exists (Import_Path) then
               Ada.Text_IO.Put_Line ("Cannot open file " & Import_Path);
               return;
            end if;

            while Lines /= "" and then First <= Lines'Last loop
               declare
                  Stop : constant Natural :=
                    Ada.Strings.Fixed.Index
                      (Source  => Lines,
                       Pattern => String'(1 => ASCII.LF),
                       From    => First);
                  Last : constant Natural :=
                    (if Stop = 0 then Lines'Last else Stop - 1);
                  Line : constant String :=
                    (if Last >= First then Lines (First .. Last) else "");
                  Comma : constant Natural :=
                    Ada.Strings.Fixed.Index (Line, ",");
               begin
                  if Line /= "" and then Comma /= 0 then
                     declare
                        List_Name : constant String :=
                          Line (Line'First .. Comma - 1);
                        Account : constant String :=
                          Line (Comma + 1 .. Line'Last);
                     begin
                        if List_Name /= "" and then Account /= "" then
                           declare
                              List_ID : constant String :=
                                Stabbypossum_Storage.List_Create
                                  (User, List_Name);
                              Actor : Stabbypossum_Storage.Text;
                              UID : Stabbypossum_Storage.Text;
                              Status : constant Integer :=
                                Stabbypossum_S2S_HTTP.Webfinger_Request
                                  (Config, Account, Actor, UID);
                              Actor_URL : constant String :=
                                Ada.Strings.Unbounded.To_String (Actor);
                           begin
                              if Status >= 200
                                and then Status <= 299
                                and then List_ID /= ""
                                and then Actor_URL /= ""
                              then
                                 if not Stabbypossum_Storage.List_Add_Member
                                   (User, List_ID, Actor_URL)
                                 then
                                    Ada.Command_Line.Set_Exit_Status
                                      (Ada.Command_Line.Failure);
                                 elsif not Stabbypossum_Storage.Is_Following
                                   (User, Actor_URL)
                                   and then not Stabbypossum_Queue.Follow_Actor
                                     (Config, User, Actor_URL)
                                 then
                                    Ada.Command_Line.Set_Exit_Status
                                      (Ada.Command_Line.Failure);
                                 end if;
                              end if;
                           end;
                        end if;
                     end;
                  end if;

                  exit when Stop = 0;
                  First := Stop + 1;
               end;
            end loop;
         exception
            when others =>
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end;
      end;
   elsif Ada.Command_Line.Argument (1) = "import_block_list" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum import_block_list <basedir> <uid> <file>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Name : constant String :=
           Ada.Directories.Simple_Name (Command_Arg (2));
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         declare
            Import_Path : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose
                   (Ada.Strings.Unbounded.To_String (User.Basedir), "import"),
                 Name);
            Lines : constant String :=
              Ada.Strings.Unbounded.To_String (Read_Text_Lines (Import_Path));
            First : Natural := Lines'First;
         begin
            if not Stabbypossum_FS.Exists (Import_Path) then
               Ada.Text_IO.Put_Line ("Cannot open file " & Import_Path);
               return;
            end if;

            while Lines /= "" and then First <= Lines'Last loop
               declare
                  Stop : constant Natural :=
                    Ada.Strings.Fixed.Index
                      (Source  => Lines,
                       Pattern => String'(1 => ASCII.LF),
                       From    => First);
                  Last : constant Natural :=
                    (if Stop = 0 then Lines'Last else Stop - 1);
                  Line : constant String :=
                    (if Last >= First then Lines (First .. Last) else "");
               begin
                  if Line /= ""
                    and then Ada.Strings.Fixed.Index (Line, "@") /= 0
                  then
                     declare
                        Actor : Stabbypossum_Storage.Text;
                        UID : Stabbypossum_Storage.Text;
                        Status : constant Integer :=
                          Stabbypossum_S2S_HTTP.Webfinger_Request
                            (Config, Line, Actor, UID);
                     begin
                        if Status >= 200
                          and then Status <= 299
                          and then Ada.Strings.Unbounded.To_String
                            (Actor) /= ""
                          and then not Stabbypossum_Storage.Is_Silenced
                            (User,
                             Ada.Strings.Unbounded.To_String (Actor))
                        then
                           --  An imported block list: None.
                           if not Stabbypossum_Queue.Block_Account
                             (Config, User,
                              Ada.Strings.Unbounded.To_String (Actor),
                              Origin => "import")
                           then
                              Ada.Command_Line.Set_Exit_Status
                                (Ada.Command_Line.Failure);
                           end if;
                        end if;
                     end;
                  end if;

                  exit when Stop = 0;
                  First := Stop + 1;
               end;
            end loop;
         exception
            when others =>
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end;
      end;
   elsif Ada.Command_Line.Argument (1) = "verify_links" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum verify_links <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Queue.Verify_Links (User) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot verify links");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "timeline" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum timeline <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         Ada.Text_IO.Put_Line
           (Stabbypossum_JSON.Write
              (Stabbypossum_Storage.Timeline_Top_Level (Config, User, 256)));
      end;
   elsif Ada.Command_Line.Argument (1) = "search" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum search <basedir> <uid> <regex>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         declare
            Results : constant Stabbypossum_JSON.Value :=
              Stabbypossum_Storage.Content_Search
                (Config, User, Command_Arg (2), 0);
         begin
            for Index in 1 .. Stabbypossum_JSON.Length (Results) loop
               declare
                  Item : constant Stabbypossum_JSON.Value :=
                    Stabbypossum_JSON.Get (Results, Index);
               begin
                  if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
                     Ada.Text_IO.Put_Line
                       (Ada.Strings.Unbounded.To_String (User.Actor)
                        & "/admin/p/" & String'(Stabbypossum_JSON.Get (Item)));
                  end if;
               end;
            end loop;
         end;
      end;
   elsif Ada.Command_Line.Argument (1) = "top_ten" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum top_ten <basedir> <uid> [N]");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
         Count : Natural := 10;

         function Int_Item
           (Row   : Stabbypossum_JSON.Value;
            Index : Positive) return Integer
         is
            Item : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Get (Row, Index);
         begin
            if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Integer_Value then
               return Integer'(Stabbypossum_JSON.Get (Item));
            end if;

            return 0;
         end Int_Item;

         Star_UTF8 : constant String :=
           Character'Val (16#E2#)
           & Character'Val (16#98#)
           & Character'Val (16#85#);
         Cycle_UTF8 : constant String :=
           Character'Val (16#E2#)
           & Character'Val (16#86#)
           & Character'Val (16#BA#);
         Smile_UTF8 : constant String :=
           Character'Val (16#E2#)
           & Character'Val (16#98#)
           & Character'Val (16#BA#);

         procedure Put_UTF8_Line (Value : String) is
            Line : aliased constant String := Value & ASCII.LF;
            Written : constant Integer :=
              GNAT.OS_Lib.Write
                (GNAT.OS_Lib.Standout, Line'Address, Line'Length);
            pragma Unreferenced (Written);
         begin
            null;
         end Put_UTF8_Line;
      begin
         if Command_Arg_Count >= 2 then
            Count := Natural'Value (Command_Arg (2));
         end if;

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         declare
            Results : constant Stabbypossum_JSON.Value :=
              Stabbypossum_Storage.Top_Ten (Config, User, Count);
         begin
            for Index in 1 .. Stabbypossum_JSON.Length (Results) loop
               declare
                  Row_Value : constant Stabbypossum_JSON.Value :=
                    Stabbypossum_JSON.Get (Results, Index);
               begin
                  if Stabbypossum_JSON.Kind (Row_Value) = Stabbypossum_JSON.Array_Value then
                     declare
                        Row : constant Stabbypossum_JSON.Value :=
                          Stabbypossum_JSON.Get (Row_Value);
                        ID_Item : constant Stabbypossum_JSON.Value :=
                          Stabbypossum_JSON.Get (Row, 1);
                     begin
                        if Stabbypossum_JSON.Kind (ID_Item) = Stabbypossum_JSON.String_Value then
                           Put_UTF8_Line
                             (String'(Stabbypossum_JSON.Get (ID_Item))
                              & " "
                              & Image (Natural (Int_Item (Row, 2)))
                              & Star_UTF8 & " "
                              & Image (Natural (Int_Item (Row, 3)))
                              & Cycle_UTF8 & " "
                              & Image (Natural (Int_Item (Row, 4)))
                              & Smile_UTF8);
                        end if;
                     end;
                  end if;
               end;
            end loop;
         end;
      exception
         when Constraint_Error =>
            Ada.Text_IO.Put_Line ("stabbypossum: invalid count");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end;
   elsif Ada.Command_Line.Argument (1) = "export_posts" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum export_posts <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Storage.Export_Posts (Config, User) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot export posts");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;
      end;
   elsif Ada.Command_Line.Argument (1) = "export_csv" then
      if Command_Basedir = "" or else Command_Arg_Count < 1 then
         Ada.Text_IO.Put_Line ("usage: stabbypossum export_csv <basedir> <uid>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         if not Stabbypossum_Storage.Export_CSV (Config, User) then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot export csv");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         end if;

         --  The account lists as the settings page gives them, under
         --  the names Mastodon's own export uses.
         declare
            Dir : constant String :=
              Ada.Directories.Compose
                (Ada.Strings.Unbounded.To_String (User.Basedir), "export");

            procedure Write_List
              (Kind      : Stabbypossum_Account_Lists.List_Kind;
               File_Name : String) is
            begin
               if not Stabbypossum_FS.Write_Exact_Text_File_Under
                 (Dir, Ada.Directories.Compose (Dir, File_Name),
                  Stabbypossum_Account_Lists.Export (Config, User, Kind))
               then
                  Ada.Text_IO.Put_Line ("stabbypossum: cannot write " & File_Name);
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               end if;
            end Write_List;
         begin
            Stabbypossum_FS.Create_Path (Dir);
            Write_List (Stabbypossum_Account_Lists.Following,
                        "following_accounts.csv");
            Write_List (Stabbypossum_Account_Lists.Muted, "muted_accounts.csv");
            Write_List (Stabbypossum_Account_Lists.Blocked,
                        "blocked_accounts.csv");
            Write_List (Stabbypossum_Account_Lists.Followers, "followers.csv");
            Write_List (Stabbypossum_Account_Lists.Policy, "policy.csv");
         end;
      end;
   elsif Ada.Command_Line.Argument (1) = "s2s-headers"
     or else Ada.Command_Line.Argument (1) = "s2s-headers-rfc9421"
   then
      if Command_Basedir = "" or else Command_Arg_Count < 3 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum s2s-headers <basedir> <uid> "
            & "<method> <url> [body]");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User   : Stabbypossum_Storage.User;
         Payload : constant String :=
           (if Command_Arg_Count >= 4
            then Command_Arg (4)
            else "");
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         Ada.Text_IO.Put_Line
           (Stabbypossum_JSON.Write
              ((if Ada.Command_Line.Argument (1) = "s2s-headers-rfc9421"
                then Stabbypossum_S2S_HTTP.Sign_Payload_RFC9421
                  (Config, User, Command_Arg (2), Command_Arg (3), Payload)
                else Stabbypossum_S2S_HTTP.Sign_Payload
                  (Config, User, Command_Arg (2), Command_Arg (3), Payload))));
      end;
   elsif Ada.Command_Line.Argument (1) = "s2s-check-signature" then
      if Command_Basedir = "" or else Command_Arg_Count < 2 then
         Ada.Text_IO.Put_Line
           ("usage: stabbypossum s2s-check-signature "
            & "<basedir> <uid> <req-json-file>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         User   : Stabbypossum_Storage.User;
         Req    : constant Stabbypossum_JSON.Value :=
           Stabbypossum_JSON.Read
             (Read_File (Command_Arg (2)));
         Key_ID : Stabbypossum_Storage.Text;
         Error  : Stabbypossum_Storage.Text;
      begin
         Stabbypossum_Log.Initialize (False);

         if not Stabbypossum_Storage.Open_User
           (Config, Command_Arg (1), User)
         then
            Ada.Text_IO.Put_Line ("stabbypossum: cannot open user");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         declare
            Result : constant
              Stabbypossum_S2S_HTTP.Signature_Verification_Result :=
                Stabbypossum_S2S_HTTP.Verify_Signature
                  (Config,
                   Req,
                   Key_ID,
                   Error,
                   Fetch_UID => Ada.Strings.Unbounded.To_String (User.UID));
         begin
            if Result = Stabbypossum_S2S_HTTP.Signature_Verified then
               Ada.Text_IO.Put_Line
                 ("ok " & Ada.Strings.Unbounded.To_String (Key_ID));
            elsif Result = Stabbypossum_S2S_HTTP.Signature_Transient then
               Ada.Text_IO.Put_Line
                 ("retry " & Ada.Strings.Unbounded.To_String (Error));
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            else
               Ada.Text_IO.Put_Line
                 ("bad " & Ada.Strings.Unbounded.To_String (Error));
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            end if;
         end;
      end;
   elsif Ada.Command_Line.Argument (1) = "spool-selftest" then
      if not Ada.Environment_Variables.Exists
        ("STABBYPOSSUM_ALLOW_SPOOL_SELFTEST")
        or else Ada.Environment_Variables.Value
          ("STABBYPOSSUM_ALLOW_SPOOL_SELFTEST") /= "1"
        or else Command_Basedir = ""
      then
         Ada.Text_IO.Put_Line
           ("stabbypossum: spool self-test is disabled");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      Stabbypossum_Log.Initialize (False);
      if Stabbypossum_Spool_Selftest.Run (Command_Basedir) then
         Ada.Text_IO.Put_Line ("spool self-test ok");
      else
         Ada.Text_IO.Put_Line ("stabbypossum: spool self-test failed");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   elsif Ada.Command_Line.Argument (1) = "httpd" then
      if Command_Basedir = "" then
         Ada.Text_IO.Put_Line ("usage: stabbypossum httpd <basedir>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         Error  : Stabbypossum_Storage.Text;
      begin
         -- Idempotent and safe to repeat on every restart, so an
         -- unattended deploy (Drone/Swarm rolling update, no operator
         -- ever runs `stabbypossum upgrade` by hand) still self-migrates:
         -- master key bootstrap and per-user signing-key keystore
         -- migration run here before the server starts accepting
         -- connections. Deliberately NOT the full Upgrade_Server: that
         -- also carries disk-layout migrations which hard-fail on an
         -- old/missing layout version, and refusing to ever start the
         -- server on unattended data would be worse than the plaintext
         -- key.json this keystore work is replacing. Layout migrations
         -- stay an explicit `stabbypossum upgrade` action.
         if not Stabbypossum_Storage.Bootstrap_Signing_Keystore
           (Command_Basedir, Error)
         then
            Ada.Text_IO.Put_Line
              ("stabbypossum: startup keystore bootstrap failed: "
               & Ada.Strings.Unbounded.To_String (Error));
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         Stabbypossum_Log.Initialize (Config.Debug);

         --  Reputation is a view of the user caches rather than a
         --  layout, and a missing directory means it has never been
         --  built.  Rebuilding recomputes it from those caches, so it
         --  cannot fail the server and cannot lose anything -- which
         --  is why it sits here and not with the layout migrations the
         --  comment above deliberately keeps out of startup.
         --  The old block, mute and probe stores become rows before
         --  anything is taken in: nothing reads them any more.
         Stabbypossum_Remote_Policy_Convert.Run (Config);
         --  The federated timeline becomes the Home of the system user
         --  federated (doc/federated-user.md); a failure is said at ERR
         --  and the old folder stays, read by nothing, until it moves.
         declare
            Moved : constant Boolean :=
              Stabbypossum_Local_Delivery.Move_Federated_Home (Config);
            pragma Unreferenced (Moved);
         begin
            null;
         end;
         --  No private key in clear left on disk by an older release.
         Stabbypossum_Storage.Remove_Left_Key_Files (Config);
         --  No mail address, webhook, ntfy, Telegram or SMTP setting kept
         --  for the notification channels that are gone.
         Stabbypossum_Storage.Remove_Notification_Channels (Config);
         --  Every row onto the nearest of the five flags; what cannot be
         --  moved is logged at ERR and tried again at the next start.
         declare
            Rows_Moved  : constant Boolean :=
              Stabbypossum_Remote_Policy_Rows.Migrate
                (Ada.Strings.Unbounded.To_String (Config.Basedir));
         begin
         if not Rows_Moved then
            Stabbypossum_Log.Error_XULF
              (Context => "remote.policy",
               Event   => "migration-incomplete",
               Reason  => "uuid",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Extra   => Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "retry");
         end if;
         end;

         --  The key /actor signs with.  Without it what the server asks
         --  on nobody's behalf goes out signed by an account as before,
         --  and the next start tries again.
         if not Stabbypossum_Storage.Ensure_Instance_Key (Config) then
            Stabbypossum_Log.Error_XULF
              (Context => "app.startup",
               Event   => "instance-key-missing",
               Reason  => "keypair-not-created",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Extra   => Stabbypossum_Log.Field ("retry", "next-start"),
               Required_Fields => "retry");
         end if;

         if not Stabbypossum_Host_Resources.Arenas_Limited then
            Stabbypossum_Log.Error_XULF
              (Context => "app.startup",
               Event   => "heap-arenas-not-limited",
               Reason  => "mallopt-refused",
               File    => "src/app/stabbypossum.adb",
               Line    => 1,
               Extra   => Stabbypossum_Log.Field ("retry", "next-start"),
               Required_Fields => "retry");
         end if;

         if Stabbypossum_Instance_Reputation.Rebuild_Needed (Config) then
            declare
               Hosts : constant Natural :=
                 Stabbypossum_Instance_Reputation.Rebuild (Config);
            begin
               Stabbypossum_Log.Info_XULF
                 (Context => "instance.reputation",
                  Event   => "rebuilt",
                  Reason  => "no-rebuild-marker",
                  File    => "src/app/stabbypossum.adb",
                  Line    => 4151,
                  Site    => "xulf-5d84c1b2-7a93-4e6f-8c05-2b71f9ad3e44",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "rebuild-reputation")
                    & Stabbypossum_Log.Field ("hosts", Hosts)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "action,hosts,retry");
            end;
         end if;

         --  Serve performs the single coordinated v1 -> v2 activation before
         --  binding HTTP.  Once ACTIVE exists startup must not inspect or
         --  mutate any legacy queue or timeline index.
         Serve (Config.Port, Command_Basedir);
      end;
   elsif Ada.Command_Line.Argument (1) = "state" then
      if Command_Basedir = "" then
         Ada.Text_IO.Put_Line ("usage: stabbypossum state <basedir>");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;

      declare
         Config : constant Stabbypossum_Server_Config.Server_Config :=
           Stabbypossum_Server_Config.Load (Command_Basedir);
         State_Path : constant String :=
           Ada.Directories.Compose
             (Ada.Strings.Unbounded.To_String (Config.Basedir),
              "server.state.json");
      begin
         if not Stabbypossum_FS.Exists (State_Path) then
            Ada.Text_IO.Put_Line
              ("error: shm object error (No such file or directory) "
               & "server not running?");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;

         declare
            State : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Read (Read_File (State_Path));
            Started : constant Natural :=
              JSON_Natural_Field (State, "started", Unix_Now);
            Threads : constant Natural :=
              Natural'Max (JSON_Natural_Field (State, "threads", 4), 1);
            Uptime : constant Natural :=
              (if Unix_Now > Started then Unix_Now - Started else 0);
         begin
            Ada.Text_IO.Put_Line
              ("server: "
               & Ada.Strings.Unbounded.To_String (Config.Host)
               & " (stabbypossum)");
            Ada.Text_IO.Put_Line ("uptime: " & Uptime_Image (Uptime));
            Ada.Text_IO.Put_Line
              ("job fifo size (cur): "
               & Image (JSON_Natural_Field (State, "job_fifo_size")));
            Ada.Text_IO.Put_Line
              ("job fifo size (peak): "
               & Image (JSON_Natural_Field (State, "peak_job_fifo_size")));

            for Index in 0 .. Threads - 1 loop
               Ada.Text_IO.Put_Line
                 ("thread #" & Image (Index) & " state: waiting");
            end loop;
         end;
      exception
         when others =>
            Ada.Text_IO.Put_Line
              ("error: shm object error (No such file or directory) "
               & "server not running?");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end;
   elsif Ada.Command_Line.Argument (1) = "--serve" then
      Serve (Port_Argument, Basedir_Argument);
   else
      Ada.Text_IO.Put_Line ("stabbypossum: unknown argument");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
exception
   when Error : others =>
      Stabbypossum_Log.Error_XULF
        (Context => "app.main",
         Event   => "unhandled-exception",
         Reason  => Ada.Exceptions.Exception_Name (Error),
         File    => "src/app/stabbypossum.adb",
         Line    => 1,
         Site    => "xulf-a3b5a122-e2d0-428b-bb4c-e424bb6a0214",
         Extra   =>
           Stabbypossum_Log.Field
             ("message", Ada.Exceptions.Exception_Message (Error))
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "message,retry");
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "stabbypossum: " & Ada.Exceptions.Exception_Name (Error) & ": "
         & Ada.Exceptions.Exception_Message (Error));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      --  Nor waits for the library tasks after a failure.
      GNAT.OS_Lib.OS_Exit (1);
end Stabbypossum;
