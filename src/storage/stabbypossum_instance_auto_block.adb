with Ada.Calendar;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;
with Stabbypossum_JSON;

with Stabbypossum_FS;
with Stabbypossum_Instance_Health_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Policy_Reasons;
with Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_String_Helpers;

--  Every state an instance can be in is a row of the instance table now.
--  What is left of its own is the count of failed deliveries that sends
--  the probe, and the marker of the last sweep.
package body Stabbypossum_Instance_Auto_Block is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Instance_Policy_Helpers.Policy_Decision;

   package Rows renames Stabbypossum_Remote_Policy_Rows;
   package Reasons renames Stabbypossum_Policy_Reasons;

   --  What a failed probe costs an instance: seven days, ten a day.
   Probe_Failed : constant String := "probe failed";
   Probe_Failed_Limit : constant Stabbypossum_Remote_Policy.Limit :=
     (Latency => 7 * Reasons.Day, Maximum => 10,
      Per     => Stabbypossum_Remote_Policy.Per_Day);

   protected State_Mutex is
      entry Acquire;
      procedure Release;
   private
      Busy : Boolean := False;
   end State_Mutex;

   protected body State_Mutex is
      entry Acquire when not Busy is
      begin
         Busy := True;
      end Acquire;

      procedure Release is
      begin
         Busy := False;
      end Release;
   end State_Mutex;

   function Trigger_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "instance-policy-trigger"),
         GNAT.MD5.Digest (Host) & ".json"));

   function Standing (Base, Host : String; Item : out Rows.Row)
      return Boolean is
     (Base /= "" and then Host /= ""
      and then Rows.Active (Base, Rows.Instance_Table (Base), Host, Item));

   function Is_Blocked
     (Base : String;
      Host : String) return Boolean
   is
      Item : Rows.Row;
   begin
      return Standing (Base, Host, Item)
        and then Rows.Is_Block (Item, Instance => True);
   end Is_Blocked;

   function Is_Manually_Blocked
     (Base : String;
      Host : String) return Boolean
   is
      Item : Rows.Row;
   begin
      return Standing (Base, Host, Item)
        and then Rows.Is_Block (Item, Instance => True)
        and then not Rows.Is_Automatic (Item);
   end Is_Manually_Blocked;

   function Is_Automatically_Blocked
     (Base : String;
      Host : String) return Boolean
   is
      Item : Rows.Row;
   begin
      return Standing (Base, Host, Item)
        and then Rows.Is_Block (Item, Instance => True)
        and then Rows.Is_Automatic (Item);
   end Is_Automatically_Blocked;

   function Is_Opaque
     (Base : String;
      Host : String) return Boolean
   is
      pragma Unreferenced (Base, Host);
   begin
      return False;
   end Is_Opaque;

   function Is_Administratively_Passed
     (Base : String;
      Host : String) return Boolean
   is
      pragma Unreferenced (Base, Host);
   begin
      return False;
   end Is_Administratively_Passed;

   procedure Log_Row_Failure (Host, Action : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "instance_policy.row",
         Event   => "row-not-written",
         Reason  => Action,
         File    => "src/storage/stabbypossum_instance_auto_block.adb",
         Line    => 1,
         Site    => "xulf-7d3a91c4-2e58-4b06-a1f9-5c8e0b6d4f27",
         Extra   =>
           Stabbypossum_Log.Field ("host", Host)
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "host,retry");
   end Log_Row_Failure;

   function Record_Delivery_Result
     (Base        : String;
      Remote_Host : String;
      Successful  : Boolean) return Integer
   is
      use Stabbypossum_JSON;
      Trigger_Dir : constant String :=
        Ada.Directories.Compose (Base, "instance-policy-trigger");
      Counter_File : constant String := Trigger_Path (Base, Remote_Host);
      Current : Natural := 0;
      Next    : Natural := 0;
      Held    : Boolean := False;
      Trigger : Boolean := False;
      OK      : Boolean := True;
      Locked  : Boolean := False;
      Item    : Rows.Row;
   begin
      if Base = "" or else Remote_Host = "" then
         return -1;
      end if;

      State_Mutex.Acquire;
      Locked := True;
      --  An instance that already has a row has been decided on; the
      --  probe would only say again what the row says.
      Held := Standing (Base, Remote_Host, Item);

      if Stabbypossum_FS.Exists_Under (Base, Counter_File) then
         begin
            declare
               Root : constant Stabbypossum_JSON.Value := Read
                 (Stabbypossum_FS.Read_Text_File_Under (Base, Counter_File));
            begin
               if Kind (Root) = Object_Value
                 and then Has_Field (Root, "consecutive_failures")
                 and then Kind (Field (Root, "consecutive_failures"))
                   = Integer_Value
                 and then Integer'(Get (Root, "consecutive_failures")) >= 0
               then
                  Current := Natural'Min
                    (Natural (Integer'(Get (Root, "consecutive_failures"))),
                     Stabbypossum_Instance_Policy_Helpers
                       .Probe_Failure_Threshold);
               end if;
            end;
         exception
            when others =>
               Current := 0;
         end;
      end if;

      if Successful or else Held then
         OK := Stabbypossum_FS.Delete_File_Under (Base, Counter_File);
      else
         Next := Stabbypossum_Instance_Policy_Helpers
           .Next_Consecutive_Failure_Count (Current, Successful => False);
         Trigger := Stabbypossum_Instance_Policy_Helpers.Should_Trigger_Probe
           (Next, Already_Auto_Nuked => False, Already_Opaque => False);
         declare
            Entry_JSON : Stabbypossum_JSON.Value := Create_Object;
         begin
            Set_Field (Entry_JSON, "schema", Integer'(1));
            Set_Field (Entry_JSON, "host", Remote_Host);
            Set_Field (Entry_JSON, "consecutive_failures", Integer (Next));
            OK := Stabbypossum_FS.Create_Path_Under (Base, Trigger_Dir)
              and then Stabbypossum_FS.Write_Text_File_Under
                (Base, Counter_File, Write (Entry_JSON));
         end;
      end if;

      if not OK then
         Stabbypossum_Log.Error_XULF
           (Context => "instance_policy.trigger",
            Event   => "counter-not-written",
            Reason  => "counter-storage-failed",
            File    => "src/storage/stabbypossum_instance_auto_block.adb",
            Line    => 2,
            Site    => "xulf-f6e39071-b214-47dc-9bfd-227d319cae95",
            Extra   =>
              Stabbypossum_Log.Field ("remote-host", Remote_Host)
              & Stabbypossum_Log.Field ("path", Counter_File)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "remote-host,path,retry");
      end if;

      State_Mutex.Release;
      Locked := False;
      return (if not OK then -1 elsif Trigger then 1 else 0);
   exception
      when others =>
         if Locked then
            State_Mutex.Release;
         end if;
         return -1;
   end Record_Delivery_Result;

   --  The probe writes only rows.  Shut out, or no answer worth the
   --  name: seven days and ten a day.  Clear: the row it wrote earlier
   --  is resurrected.  A row somebody wrote by hand is left alone.
   function Apply_Probe_Report
     (Base        : String;
      Remote_Host : String;
      Software    : String;
      Report      : Stabbypossum_Instance_Policy_Helpers.Probe_Report)
      return Integer
   is
      pragma Unreferenced (Software);
      Decision : constant Stabbypossum_Instance_Policy_Helpers.Policy_Decision
        := Stabbypossum_Instance_Policy_Helpers.Decide (Report);
      Table  : constant String := Rows.Instance_Table (Base);
      OK     : Boolean;
      Locked : Boolean := False;
   begin
      if Base = "" or else Remote_Host = "" then
         return -3;
      end if;

      State_Mutex.Acquire;
      Locked := True;
      if Decision = Stabbypossum_Instance_Policy_Helpers.Policy_Green then
         OK := Rows.Resurrect (Base, Table, Remote_Host);
      else
         OK := Rows.Put
           (Base, Table, Remote_Host,
            Reason     => Probe_Failed,
            Origin     => Rows.Origin_Probe,
            Instance   => True,
            Has_Values => True,
            Values     => Probe_Failed_Limit);
      end if;
      OK := OK
        and then Stabbypossum_FS.Delete_File_Under
          (Base, Trigger_Path (Base, Remote_Host));
      State_Mutex.Release;
      Locked := False;

      if not OK then
         Log_Row_Failure (Remote_Host, "probe-report");
         return -1;
      end if;
      return 0;
   exception
      when others =>
         if Locked then
            State_Mutex.Release;
         end if;
         return -1;
   end Apply_Probe_Report;

   function Handle_Signed_Activity
     (Base        : String;
      Actor_URL   : String;
      Remote_Host : String) return Integer
   is
      pragma Unreferenced (Actor_URL);
   begin
      if Base = "" or else Remote_Host = "" then
         return -1;
      end if;
      --  A signed activity says the instance talks to us: the count of
      --  failed deliveries starts again.
      return (if Stabbypossum_FS.Delete_File_Under
                (Base, Trigger_Path (Base, Remote_Host))
              then -2 else -1);
   exception
      when others =>
         return -1;
   end Handle_Signed_Activity;

   --  The administrator lets through an instance the probe held back.
   function Pass_Opaque
     (Base        : String;
      Remote_Host : String) return Integer
   is
   begin
      if Is_Manually_Blocked (Base, Remote_Host) then
         return -3;
      end if;
      return (if Rows.Resurrect (Base, Rows.Instance_Table (Base), Remote_Host)
              then 0 else -1);
   exception
      when others =>
         return -1;
   end Pass_Opaque;

   function Block
     (Base     : String;
      Instance : String;
      Host     : String) return Integer
   is
      pragma Unreferenced (Instance);
   begin
      if Base = "" or else Host = "" then
         return -1;
      elsif Is_Manually_Blocked (Base, Host) then
         return -2;
      end if;
      if not Rows.Put
        (Base, Rows.Instance_Table (Base), Host,
         Reason   => Reasons.Name (Reasons.Block),
         Origin   => Rows.Origin_Hand,
         Instance => True)
      then
         Log_Row_Failure (Host, "block");
         return -1;
      end if;
      return 0;
   exception
      when others =>
         return -1;
   end Block;

   function Unblock
     (Base : String;
      Host : String) return Integer
   is
   begin
      if not Is_Blocked (Base, Host) then
         return -2;
      end if;
      return (if Rows.Remove (Base, Rows.Instance_Table (Base), Host)
              then 0 else -1);
   exception
      when others =>
         return -1;
   end Unblock;

   function Set_Nuked
     (Base       : String;
      Instance   : String;
      Host       : String;
      Local_Host : String;
      Nuked      : Boolean) return Integer
   is
      use type Stabbypossum_Instance_Health_Helpers.Nuke_Transition;
      Transition : constant Stabbypossum_Instance_Health_Helpers
        .Nuke_Transition :=
          Stabbypossum_Instance_Health_Helpers.Select_Nuke_Transition
            (Target_Is_HTTP   => Stabbypossum_String_Helpers.Is_HTTP_URL
               (Instance),
             Target_Host      => Host,
             Local_Host       => Local_Host,
             Requested_Nuked  => Nuked,
             Manually_Blocked => Is_Manually_Blocked (Base, Host),
             Automatically_Blocked => Is_Automatically_Blocked (Base, Host));
   begin
      if Base = "" then
         return -1;
      end if;
      case Transition is
         when Stabbypossum_Instance_Health_Helpers.Reject_Nuke_Target =>
            return -3;
         when Stabbypossum_Instance_Health_Helpers.Keep_Nuke_State =>
            return 0;
         when Stabbypossum_Instance_Health_Helpers.Create_Manual_Block =>
            --  By hand, over whatever the code had written.
            if not Rows.Remove (Base, Rows.Instance_Table (Base), Host) then
               Log_Row_Failure (Host, "nuke");
               return -1;
            end if;
            return Block (Base, Instance, Host);
         when Stabbypossum_Instance_Health_Helpers.Remove_Manual_Block =>
            return (if Rows.Remove (Base, Rows.Instance_Table (Base), Host)
                    then 0 else -1);
      end case;
   exception
      when others =>
         return -1;
   end Set_Nuked;

   Unix_Epoch : constant Ada.Calendar.Time :=
     Ada.Calendar.Time_Of (1970, 1, 1);

   function Sweep_Marker (Base : String; State : Automatic_State)
      return String
   is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "instance-policy"),
         (case State is
            when Blocked_Automatically => "last-sweep-automatic",
            when Opaque_Instance       => "last-sweep-opaque")));

   function Now_Epoch return Stabbypossum_Sweep_Schedule.Epoch_Seconds is
      Raw : constant Long_Long_Integer :=
        Long_Long_Integer (Ada.Calendar.Clock - Unix_Epoch);
   begin
      if Raw <= 0 then
         return 0;
      elsif Raw >= Stabbypossum_Sweep_Schedule.Epoch_Seconds'Last then
         return Stabbypossum_Sweep_Schedule.Epoch_Seconds'Last;
      end if;

      return Stabbypossum_Sweep_Schedule.Epoch_Seconds (Raw);
   exception
      --  A clock far outside what Ada.Calendar will subtract is not a
      --  reason to stop sweeping; it reads as "long ago", which sweeps.
      when others =>
         return 0;
   end Now_Epoch;

   function Seconds_Since_Sweep
     (Base  : String;
      State : Automatic_State)
      return Stabbypossum_Sweep_Schedule.Clock_Seconds
   is
      Never : constant Stabbypossum_Sweep_Schedule.Clock_Seconds :=
        Stabbypossum_Sweep_Schedule.Clock_Seconds'Last;
      Marker : constant String := Sweep_Marker (Base, State);
      Raw    : Unbounded_String;
      Got    : Boolean := False;
   begin
      if Base = "" then
         return Never;
      end if;

      Stabbypossum_FS.Read_Exact_File_Under (Base, Marker, Raw, Got);

      if not Got then
         return Never;
      end if;

      declare
         Text : constant String :=
           Ada.Strings.Fixed.Trim (To_String (Raw), Ada.Strings.Both);
         Then_At : constant Long_Long_Integer := Long_Long_Integer'Value (Text);
      begin
         if Then_At < 0
           or else Then_At > Stabbypossum_Sweep_Schedule.Epoch_Seconds'Last
         then
            return Never;
         end if;

         return Stabbypossum_Sweep_Schedule.Elapsed
           (Stabbypossum_Sweep_Schedule.Epoch_Seconds (Then_At), Now_Epoch);
      end;
   exception
      --  An unreadable marker means we cannot tell when we last swept,
      --  and the safe answer is to sweep.
      when others =>
         return Never;
   end Seconds_Since_Sweep;

   procedure Note_Sweep
     (Base  : String;
      State : Automatic_State)
   is
      Written : Boolean;
   begin
      if Base = "" then
         return;
      end if;

      Written := Stabbypossum_FS.Create_Path_Under
        (Base, Ada.Directories.Compose (Base, "instance-policy"))
        and then Stabbypossum_FS.Write_Text_File_Under
          (Base, Sweep_Marker (Base, State),
           Ada.Strings.Fixed.Trim
             (Long_Long_Integer'Image (Long_Long_Integer (Now_Epoch)),
              Ada.Strings.Both));

      if not Written then
         --  Not fatal, but it means the next start sweeps again: worth
         --  a line, because a marker that never lands turns a daily
         --  sweep into one on every restart.
         Stabbypossum_Log.Error_XULF
           (Context => "instance_policy.reconcile",
            Event   => "sweep-mark-failed",
            Reason  => "marker-not-written",
            File    => "src/storage/stabbypossum_instance_auto_block.adb",
            Line    => 3,
            Site    => "xulf-9e2c4a71-0d53-41b8-8f26-4c07be13da95",
            Extra   =>
              Stabbypossum_Log.Field ("state", Automatic_State'Image (State)),
            Required_Fields => "state");
      end if;
   end Note_Sweep;

   --  The rows the code wrote and an event can still resurrect: those
   --  are the ones worth probing again.
   procedure Map_Hosts_In_State
     (Base    : String;
      State   : Automatic_State;
      Limit   : Natural;
      Visited : out Natural;
      Visit   : not null access procedure (Host : String))
   is
      Seen : Natural := 0;

      procedure Consider (Item : Rows.Row) is
      begin
         if Seen < Limit
           and then not Item.Resurrected
           and then Rows.Is_Automatic (Item)
         then
            Seen := Seen + 1;
            Visit (To_String (Item.Target));
         end if;
      end Consider;
   begin
      Visited := 0;
      if Base = "" or else Limit = 0 or else State = Opaque_Instance then
         return;
      end if;
      if not Rows.Scan (Base, Rows.Instance_Table (Base), Consider'Access) then
         Stabbypossum_Log.Error_XULF
           (Context => "instance_policy.reconcile",
            Event   => "sweep-interrupted",
            Reason  => "table-unreadable",
            File    => "src/storage/stabbypossum_instance_auto_block.adb",
            Line    => 4,
            Site    => "xulf-b4e07a93-6c21-4f58-9d3a-1e85c0f7d2b6",
            Extra   =>
              Stabbypossum_Log.Field ("reached", Seen)
              & Stabbypossum_Log.Field ("limit", Limit),
            Required_Fields => "reached,limit");
      end if;
      Visited := Seen;
   exception
      when others =>
         Visited := Seen;
         Stabbypossum_Log.Error_XULF
           (Context => "instance_policy.reconcile",
            Event   => "sweep-interrupted",
            Reason  => "enumeration-raised",
            File    => "src/storage/stabbypossum_instance_auto_block.adb",
            Line    => 5,
            Site    => "xulf-b4e07a93-6c21-4f58-9d3a-1e85c0f7d2b6",
            Extra   =>
              Stabbypossum_Log.Field ("reached", Seen)
              & Stabbypossum_Log.Field ("limit", Limit),
            Required_Fields => "reached,limit");
   end Map_Hosts_In_State;
end Stabbypossum_Instance_Auto_Block;
