with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;
with Stabbypossum_JSON;

with Stabbypossum_FS;
with Stabbypossum_Instance_Health_Helpers;
with Stabbypossum_Log;
with Stabbypossum_String_Helpers;

package body Stabbypossum_Instance_Auto_Block is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Instance_Policy_Helpers.Inbound_State_Action;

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

   function Digest (Host : String) return String is
     (GNAT.MD5.Digest (Host));

   function Manual_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "block"), Digest (Host)));

   function Auto_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "auto-block"), Digest (Host)));

   function Opaque_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "opaque-instance"),
         Digest (Host) & ".json"));

   function Pass_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "instance-policy-pass"),
         Digest (Host)));

   function Evidence_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "instance-policy"),
         Digest (Host) & ".json"));

   function Trigger_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "instance-policy-trigger"),
         Digest (Host) & ".json"));

   function Observation_Name
     (Observation : Stabbypossum_Instance_Policy_Helpers.Probe_Observation)
      return String
   is
   begin
      case Observation is
         when Stabbypossum_Instance_Policy_Helpers.Probe_Unknown =>
            return "unknown";
         when Stabbypossum_Instance_Policy_Helpers.Probe_Clear =>
            return "clear";
         when Stabbypossum_Instance_Policy_Helpers.Probe_Limited =>
            return "limited";
         when Stabbypossum_Instance_Policy_Helpers.Probe_Suspended =>
            return "suspended";
         when Stabbypossum_Instance_Policy_Helpers.Probe_Transient =>
            return "transient";
         when Stabbypossum_Instance_Policy_Helpers.Probe_Invalid =>
            return "invalid";
      end case;
   end Observation_Name;

   function Decision_Name
     (Decision : Stabbypossum_Instance_Policy_Helpers.Policy_Decision)
      return String
   is
   begin
      case Decision is
         when Stabbypossum_Instance_Policy_Helpers.Policy_Green =>
            return "green";
         when Stabbypossum_Instance_Policy_Helpers.Policy_Automatic_Nuke =>
            return "automatic-nuke";
         when Stabbypossum_Instance_Policy_Helpers.Policy_Opaque =>
            return "opaque";
      end case;
   end Decision_Name;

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
      Next : Natural := 0;
      Auto_Blocked : Boolean := False;
      Opaque : Boolean := False;
      Manual_Blocked : Boolean := False;
      Administratively_Passed : Boolean := False;
      Trigger : Boolean := False;
      OK : Boolean := True;
      Locked : Boolean := False;
   begin
      if Base = "" or else Remote_Host = "" then
         return -1;
      end if;

      State_Mutex.Acquire;
      Locked := True;
      Auto_Blocked := Stabbypossum_FS.Exists_Under
        (Base, Auto_Path (Base, Remote_Host));
      Opaque := Stabbypossum_FS.Exists_Under
        (Base, Opaque_Path (Base, Remote_Host));
      Manual_Blocked := Stabbypossum_FS.Exists_Under
        (Base, Manual_Path (Base, Remote_Host));
      Administratively_Passed := Stabbypossum_FS.Exists_Under
        (Base, Pass_Path (Base, Remote_Host));

      if Stabbypossum_FS.Exists_Under (Base, Counter_File) then
         begin
            declare
               Root : constant Stabbypossum_JSON.Value := Read
                 (Stabbypossum_FS.Read_Text_File_Under (Base, Counter_File));
            begin
               if Stabbypossum_JSON.Kind (Root) = Stabbypossum_JSON.Object_Value
                 and then Stabbypossum_JSON.Has_Field (Root, "consecutive_failures")
                 and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Root, "consecutive_failures")) =
                   Stabbypossum_JSON.Integer_Value
                 and then Integer'(Stabbypossum_JSON.Get (Root, "consecutive_failures")) >= 0
               then
                  Current := Natural'Min
                    (Natural (Integer'(Stabbypossum_JSON.Get (Root, "consecutive_failures"))),
                     Stabbypossum_Instance_Policy_Helpers
                       .Probe_Failure_Threshold);
               end if;
            end;
         exception
            when others =>
               Current := 0;
         end;
      end if;

      if Successful or else Auto_Blocked or else Opaque or else Manual_Blocked
        or else Administratively_Passed
      then
         OK := Stabbypossum_FS.Delete_File_Under (Base, Counter_File);
      else
         Next := Stabbypossum_Instance_Policy_Helpers
           .Next_Consecutive_Failure_Count
             (Current, Successful => False);
         Trigger := Stabbypossum_Instance_Policy_Helpers.Should_Trigger_Probe
           (Next,
            Already_Auto_Nuked => Auto_Blocked,
            Already_Opaque     => Opaque,
            Administratively_Passed => Administratively_Passed);
         declare
            Entry_JSON : Stabbypossum_JSON.Value := Create_Object;
         begin
            Stabbypossum_JSON.Set_Field (Entry_JSON, "schema", Integer'(1));
            Stabbypossum_JSON.Set_Field (Entry_JSON, "host", Remote_Host);
            Stabbypossum_JSON.Set_Field (Entry_JSON, "consecutive_failures", Integer (Next));
            OK := Stabbypossum_FS.Create_Path_Under (Base, Trigger_Dir)
              and then Stabbypossum_FS.Write_Text_File_Under
                (Base, Counter_File, Write (Entry_JSON));
         end;
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "instance_policy.trigger",
         Event   => "delivery-result-recorded",
         Reason  =>
           (if not OK then "counter-storage-failed"
            elsif Successful then "successful-delivery-reset"
            elsif Trigger then "probe-threshold-reached"
            elsif Auto_Blocked or else Opaque or else Manual_Blocked
            then "policy-state-suppressed-counter"
            else "failure-counted"),
         File    => "src/storage/stabbypossum_instance_auto_block.adb",
         Line    => 1,
         Site    => "xulf-f6e39071-b214-47dc-9bfd-227d319cae95",
         Extra   =>
           Stabbypossum_Log.Field ("action", "record-instance-delivery")
           & Stabbypossum_Log.Field ("remote-host", Remote_Host)
           & Stabbypossum_Log.Field ("successful", Boolean'Image (Successful))
           & Stabbypossum_Log.Field ("failures-before", Current)
           & Stabbypossum_Log.Field ("failures-after", Next)
           & Stabbypossum_Log.Field
             ("threshold",
              Stabbypossum_Instance_Policy_Helpers.Probe_Failure_Threshold)
           & Stabbypossum_Log.Field ("trigger-probe", Boolean'Image (Trigger))
           & Stabbypossum_Log.Field
             ("administratively-passed",
              Boolean'Image (Administratively_Passed))
           & Stabbypossum_Log.Field ("storage-ok", Boolean'Image (OK))
           & Stabbypossum_Log.Field ("retry", (if OK then "false" else "true")),
         Required_Fields =>
           "action,remote-host,successful,failures-before,failures-after,"
           & "threshold,trigger-probe,administratively-passed,storage-ok,retry");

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

   function Apply_Probe_Report
     (Base        : String;
      Remote_Host : String;
      Software    : String;
      Report      : Stabbypossum_Instance_Policy_Helpers.Probe_Report)
      return Integer
   is
      use Stabbypossum_JSON;
      Decision : constant Stabbypossum_Instance_Policy_Helpers.Policy_Decision :=
        Stabbypossum_Instance_Policy_Helpers.Decide (Report);
      Auto_Dir : constant String := Ada.Directories.Compose (Base, "auto-block");
      Opaque_Dir : constant String :=
        Ada.Directories.Compose (Base, "opaque-instance");
      Policy_Dir : constant String :=
        Ada.Directories.Compose (Base, "instance-policy");
      Auto_File : constant String := Auto_Path (Base, Remote_Host);
      Opaque_File : constant String := Opaque_Path (Base, Remote_Host);
      Policy_File : constant String := Evidence_Path (Base, Remote_Host);
      Counter_File : constant String := Trigger_Path (Base, Remote_Host);
      Manual_Before : Boolean := False;
      Auto_Before : Boolean := False;
      Opaque_Before : Boolean := False;
      Passed_Before : Boolean := False;
      State_Action :
        Stabbypossum_Instance_Policy_Helpers.Automatic_State_Action :=
          Stabbypossum_Instance_Policy_Helpers.Keep_Automatic_State;
      Entry_JSON : Stabbypossum_JSON.Value := Create_Object;
      Mutation_OK : Boolean := True;
      Evidence_OK : Boolean := False;
      Locked : Boolean := False;
   begin
      if Base = "" or else Remote_Host = "" then
         return -3;
      end if;

      State_Mutex.Acquire;
      Locked := True;
      Manual_Before := Stabbypossum_FS.Exists_Under
        (Base, Manual_Path (Base, Remote_Host));
      Auto_Before := Stabbypossum_FS.Exists_Under (Base, Auto_File);
      Opaque_Before := Stabbypossum_FS.Exists_Under (Base, Opaque_File);
      Passed_Before := Stabbypossum_FS.Exists_Under
        (Base, Pass_Path (Base, Remote_Host));
      State_Action := Stabbypossum_Instance_Policy_Helpers
        .Select_Automatic_State_Action
          (Decision,
           Already_Auto_Nuked => Auto_Before,
           Already_Opaque     => Opaque_Before);

      if not Stabbypossum_FS.Create_Path_Under (Base, Auto_Dir)
        or else not Stabbypossum_FS.Create_Path_Under (Base, Opaque_Dir)
        or else not Stabbypossum_FS.Create_Path_Under (Base, Policy_Dir)
      then
         State_Mutex.Release;
         Locked := False;
         return -1;
      end if;

      Stabbypossum_JSON.Set_Field (Entry_JSON, "schema", Integer'(1));
      Stabbypossum_JSON.Set_Field (Entry_JSON, "host", Remote_Host);
      Stabbypossum_JSON.Set_Field (Entry_JSON, "software", (if Software = "" then "unknown" else Software));
      Stabbypossum_JSON.Set_Field (Entry_JSON, "domain_blocks", Observation_Name (Report.Domain_Blocks));
      Stabbypossum_JSON.Set_Field (Entry_JSON, "account_lookup", Observation_Name (Report.Account_Lookup));
      Stabbypossum_JSON.Set_Field (Entry_JSON, "account_search", Observation_Name (Report.Account_Search));
      Stabbypossum_JSON.Set_Field (Entry_JSON, "decision",
         (if Passed_Before then "administrator-pass"
          else Decision_Name (Decision)));
      Stabbypossum_JSON.Set_Field (Entry_JSON, "checked_at",
         Ada.Calendar.Formatting.Image
           (Ada.Calendar.Clock,
            Include_Time_Fraction => False,
            Time_Zone => 0));

      if Manual_Before then
         Mutation_OK := Stabbypossum_FS.Delete_File_Under (Base, Auto_File)
           and then Stabbypossum_FS.Delete_File_Under (Base, Opaque_File);
      elsif Passed_Before then
         Mutation_OK := Stabbypossum_FS.Delete_File_Under (Base, Auto_File)
           and then Stabbypossum_FS.Delete_File_Under (Base, Opaque_File);
      else
         case State_Action is
            when Stabbypossum_Instance_Policy_Helpers.Create_Automatic_Nuke =>
               Mutation_OK := Stabbypossum_FS.Write_Text_File_Under
                 (Base, Auto_File, Remote_Host & ASCII.LF)
                 and then Stabbypossum_FS.Delete_File_Under (Base, Opaque_File);
            when Stabbypossum_Instance_Policy_Helpers.Remove_Opaque_Instance =>
               Mutation_OK := Stabbypossum_FS.Delete_File_Under
                 (Base, Opaque_File);
            when Stabbypossum_Instance_Policy_Helpers.Remove_Automatic_Nuke =>
               Mutation_OK := Stabbypossum_FS.Delete_File_Under
                 (Base, Auto_File)
                 and then Stabbypossum_FS.Delete_File_Under (Base, Opaque_File);
            when Stabbypossum_Instance_Policy_Helpers.Record_Opaque_Instance =>
               Mutation_OK := Stabbypossum_FS.Write_Text_File_Under
                 (Base, Opaque_File, Write (Entry_JSON));
            when Stabbypossum_Instance_Policy_Helpers
              .Replace_Automatic_Nuke_With_Opaque =>
               --  The peer produced a serious signed Activity, so a probe
               --  that can no longer confirm the old restriction must not
               --  leave it in auto-nuke. It becomes explicitly opaque.
               Mutation_OK := Stabbypossum_FS.Write_Text_File_Under
                 (Base, Opaque_File, Write (Entry_JSON))
                 and then Stabbypossum_FS.Delete_File_Under (Base, Auto_File);
            when Stabbypossum_Instance_Policy_Helpers.Keep_Automatic_State =>
               --  Clear stale duplicate opaque evidence while preserving an
               --  existing automatic nuke. A serious signed inbound Activity
               --  merely requests a re-probe; only a green report removes it.
               if Auto_Before and then Opaque_Before then
                  Mutation_OK := Stabbypossum_FS.Delete_File_Under
                    (Base, Opaque_File);
               end if;
         end case;
      end if;

      Evidence_OK := Stabbypossum_FS.Write_Text_File_Under
        (Base, Policy_File, Write (Entry_JSON));
      Mutation_OK := Stabbypossum_FS.Delete_File_Under (Base, Counter_File)
        and then Mutation_OK;

      Stabbypossum_Log.Debug_XULF
        (Context => "instance_policy.state",
         Event   => "probe-report-applied",
         Reason  =>
           (if Passed_Before then "administrator-pass-precedence"
            else Decision_Name (Decision)),
         File    => "src/storage/stabbypossum_instance_auto_block.adb",
         Line    => 1,
         Site    => "xulf-8fb247c8-b6bc-4a63-bd8e-64ac1505e951",
         Extra   =>
           Stabbypossum_Log.Field
             ("action",
              (if Passed_Before then "preserve-administrator-pass"
               else Decision_Name (Decision)))
           & Stabbypossum_Log.Field ("remote-host", Remote_Host)
           & Stabbypossum_Log.Field ("software", Software)
           & Stabbypossum_Log.Field
             ("state-action",
              (if Manual_Before then "manual-precedence"
               elsif Passed_Before then "administrator-pass-precedence"
               else Stabbypossum_Instance_Policy_Helpers
                 .Automatic_State_Action'Image (State_Action)))
           & Stabbypossum_Log.Field
             ("domain-blocks", Observation_Name (Report.Domain_Blocks))
           & Stabbypossum_Log.Field
             ("account-lookup", Observation_Name (Report.Account_Lookup))
           & Stabbypossum_Log.Field
             ("account-search", Observation_Name (Report.Account_Search))
           & Stabbypossum_Log.Field
             ("manual-before", Boolean'Image (Manual_Before))
           & Stabbypossum_Log.Field ("automatic-before", Boolean'Image (Auto_Before))
           & Stabbypossum_Log.Field ("opaque-before", Boolean'Image (Opaque_Before))
           & Stabbypossum_Log.Field
             ("passed-before", Boolean'Image (Passed_Before))
           & Stabbypossum_Log.Field
             ("automatic-after",
              Boolean'Image (Stabbypossum_FS.Exists_Under (Base, Auto_File)))
           & Stabbypossum_Log.Field
             ("opaque-after",
              Boolean'Image (Stabbypossum_FS.Exists_Under (Base, Opaque_File)))
           & Stabbypossum_Log.Field ("mutation-ok", Boolean'Image (Mutation_OK))
           & Stabbypossum_Log.Field ("evidence-ok", Boolean'Image (Evidence_OK))
           & Stabbypossum_Log.Field
             ("retry", (if Mutation_OK and then Evidence_OK then "false" else "true")),
         Required_Fields =>
           "action,remote-host,software,state-action,domain-blocks,account-lookup,"
           & "account-search,manual-before,automatic-before,opaque-before,"
           & "passed-before,"
           & "automatic-after,opaque-after,mutation-ok,evidence-ok,retry");

      State_Mutex.Release;
      Locked := False;
      return (if Mutation_OK and then Evidence_OK then 0 else -1);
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
      Auto_File : constant String := Auto_Path (Base, Remote_Host);
      Opaque_File : constant String := Opaque_Path (Base, Remote_Host);
      Counter_File : constant String := Trigger_Path (Base, Remote_Host);
      Auto_Before : Boolean := False;
      Opaque_Before : Boolean := False;
      State_Action :
        Stabbypossum_Instance_Policy_Helpers.Inbound_State_Action :=
          Stabbypossum_Instance_Policy_Helpers.Ignore_Inbound_Proof;
      OK : Boolean := True;
      Locked : Boolean := False;
   begin
      if Base = "" or else Remote_Host = "" then
         return -1;
      end if;

      State_Mutex.Acquire;
      Locked := True;
      Auto_Before := Stabbypossum_FS.Exists_Under (Base, Auto_File);
      Opaque_Before := Stabbypossum_FS.Exists_Under (Base, Opaque_File);
      State_Action :=
        Stabbypossum_Instance_Policy_Helpers.Select_Inbound_State_Action
          (Signature_Verified => True,
           Serious_Activity   => True,
           Already_Auto_Nuked => Auto_Before,
           Already_Opaque     => Opaque_Before);
      OK := Stabbypossum_FS.Delete_File_Under (Base, Counter_File);

      Stabbypossum_Log.Debug_XULF
        (Context => "instance_policy.inbound",
         Event   => "signed-activity-proof",
         Reason  =>
           (if not OK then "filesystem-operation-failed"
            elsif State_Action =
              Stabbypossum_Instance_Policy_Helpers.Keep_Opaque_Instance
            then "opaque-quarantine-preserved"
            else "automatic-state-not-present"),
         File    => "src/storage/stabbypossum_instance_auto_block.adb",
         Line    => 1,
         Site    => "xulf-64d71b0e-f451-4c0b-92ea-a65fd3842107",
         Extra   =>
           Stabbypossum_Log.Field
             ("action",
              (case State_Action is
                 when Stabbypossum_Instance_Policy_Helpers.Keep_Opaque_Instance =>
                    "keep-opaque-quarantine",
                 when others => "keep-state"))
           & Stabbypossum_Log.Field ("actor", Actor_URL)
           & Stabbypossum_Log.Field ("remote-host", Remote_Host)
           & Stabbypossum_Log.Field ("automatic-before", Boolean'Image (Auto_Before))
           & Stabbypossum_Log.Field ("opaque-before", Boolean'Image (Opaque_Before))
           & Stabbypossum_Log.Field ("success", Boolean'Image (OK))
           & Stabbypossum_Log.Field ("retry", (if OK then "false" else "true")),
         Required_Fields =>
           "action,actor,remote-host,automatic-before,opaque-before,success,retry");

      State_Mutex.Release;
      Locked := False;
      --  Never 1 any more: arriving traffic no longer asks for a probe,
      --  because it never proved what it was read as proving.  An
      --  instance that silenced us kept receiving our followers, so
      --  their messages arrived exactly as if nothing were wrong.  The
      --  daily sweep asks the probes instead, and this call is left with
      --  the one thing it always also did: clearing the failure counter
      --  for an instance that is plainly talking to us.
      return (if not OK then -1 else -2);
   exception
      when others =>
         if Locked then
            State_Mutex.Release;
         end if;
         return -1;
   end Handle_Signed_Activity;

   function Pass_Opaque
     (Base        : String;
      Remote_Host : String) return Integer
   is
      Pass_Dir : constant String :=
        Ada.Directories.Compose (Base, "instance-policy-pass");
      Passed : constant String := Pass_Path (Base, Remote_Host);
      Manual : constant String := Manual_Path (Base, Remote_Host);
      Automatic : constant String := Auto_Path (Base, Remote_Host);
      Opaque : constant String := Opaque_Path (Base, Remote_Host);
      Counter : constant String := Trigger_Path (Base, Remote_Host);
      Locked : Boolean := False;
      Result : Integer := -1;
   begin
      if Base = "" or else Remote_Host = "" then
         return -3;
      end if;

      State_Mutex.Acquire;
      Locked := True;
      if Stabbypossum_FS.Exists_Under (Base, Manual) then
         Result := -3;
      elsif Stabbypossum_FS.Create_Path_Under (Base, Pass_Dir)
        and then Stabbypossum_FS.Write_Text_File_Under
          (Base, Passed, Remote_Host & ASCII.LF)
        and then Stabbypossum_FS.Delete_File_Under (Base, Automatic)
        and then Stabbypossum_FS.Delete_File_Under (Base, Opaque)
        and then Stabbypossum_FS.Delete_File_Under (Base, Counter)
      then
         Result := 0;
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "instance_policy.pass",
         Event   => "administrator-pass-result",
         Reason  =>
           (if Result = 0 then "administrator-trust-recorded"
            elsif Result = -3 then "manual-nuke-precedence"
            else "filesystem-operation-failed"),
         File    => "src/storage/stabbypossum_instance_auto_block.adb",
         Line    => 1,
         Site    => "xulf-9c8e90a6-3c45-4af0-8bfd-b35139fbfd65",
         Extra   =>
           Stabbypossum_Log.Field ("action", "pass-opaque-instance")
           & Stabbypossum_Log.Field ("remote-host", Remote_Host)
           & Stabbypossum_Log.Field ("result", Result)
           & Stabbypossum_Log.Field
             ("retry", (if Result = -1 then "true" else "false")),
         Required_Fields => "action,remote-host,result,retry");

      State_Mutex.Release;
      Locked := False;
      return Result;
   exception
      when others =>
         if Locked then
            State_Mutex.Release;
         end if;
         return -1;
   end Pass_Opaque;

   function Block
     (Base     : String;
      Instance : String;
      Host     : String) return Integer
   is
      Manual : constant String := Manual_Path (Base, Host);
      Auto : constant String := Auto_Path (Base, Host);
      Opaque : constant String := Opaque_Path (Base, Host);
      Counter : constant String := Trigger_Path (Base, Host);
      Passed : constant String := Pass_Path (Base, Host);
      Locked : Boolean := False;
      Result : Integer;
   begin
      if Base = "" or else Host = "" then
         return -1;
      end if;
      State_Mutex.Acquire;
      Locked := True;
      Result :=
        (if Stabbypossum_FS.Exists_Under (Base, Manual) then -2
         elsif Stabbypossum_FS.Write_Text_File_Under
           (Base, Manual, Instance & ASCII.LF)
           and then Stabbypossum_FS.Delete_File_Under (Base, Auto)
           and then Stabbypossum_FS.Delete_File_Under (Base, Opaque)
           and then Stabbypossum_FS.Delete_File_Under (Base, Counter)
           and then Stabbypossum_FS.Delete_File_Under (Base, Passed)
         then 0 else -1);
      State_Mutex.Release;
      Locked := False;
      return Result;
   exception
      when others =>
         if Locked then
            State_Mutex.Release;
         end if;
         return -1;
   end Block;

   function Unblock
     (Base : String;
      Host : String) return Integer
   is
      Manual : constant String := Manual_Path (Base, Host);
      Automatic : constant String := Auto_Path (Base, Host);
      Opaque : constant String := Opaque_Path (Base, Host);
      Counter : constant String := Trigger_Path (Base, Host);
      Locked : Boolean := False;
      Found : Boolean;
      Result : Integer;
   begin
      if Base = "" or else Host = "" then
         return -1;
      end if;
      State_Mutex.Acquire;
      Locked := True;
      Found := Stabbypossum_FS.Exists_Under (Base, Manual)
        or else Stabbypossum_FS.Exists_Under (Base, Automatic);
      Result :=
        (if not Found then -2
         elsif Stabbypossum_FS.Delete_File_Under (Base, Manual)
           and then Stabbypossum_FS.Delete_File_Under (Base, Automatic)
           and then Stabbypossum_FS.Delete_File_Under (Base, Opaque)
           and then Stabbypossum_FS.Delete_File_Under (Base, Counter)
         then 0 else -1);
      State_Mutex.Release;
      Locked := False;
      return Result;
   exception
      when others =>
         if Locked then
            State_Mutex.Release;
         end if;
         return -1;
   end Unblock;

   function Set_Nuked
     (Base       : String;
      Instance   : String;
      Host       : String;
      Local_Host : String;
      Nuked      : Boolean) return Integer
   is
      Manual : constant String := Manual_Path (Base, Host);
      Automatic : constant String := Auto_Path (Base, Host);
      Opaque : constant String := Opaque_Path (Base, Host);
      Counter : constant String := Trigger_Path (Base, Host);
      Passed : constant String := Pass_Path (Base, Host);
      Manual_Before : Boolean := False;
      Auto_Before : Boolean := False;
      Transition : Stabbypossum_Instance_Health_Helpers.Nuke_Transition;
      Result : Integer := 0;
      Locked : Boolean := False;

      function Transition_Name return String is
      begin
         case Transition is
            when Stabbypossum_Instance_Health_Helpers.Reject_Nuke_Target =>
               return "reject-target";
            when Stabbypossum_Instance_Health_Helpers.Keep_Nuke_State =>
               return "keep-state";
            when Stabbypossum_Instance_Health_Helpers.Create_Manual_Block =>
               return "create-manual-block";
            when Stabbypossum_Instance_Health_Helpers.Remove_Manual_Block =>
               return "remove-manual-block";
         end case;
      end Transition_Name;
   begin
      if Base = "" then
         return -1;
      end if;

      State_Mutex.Acquire;
      Locked := True;
      Manual_Before := Stabbypossum_FS.Exists_Under (Base, Manual);
      Auto_Before := Stabbypossum_FS.Exists_Under (Base, Automatic);
      Transition := Stabbypossum_Instance_Health_Helpers.Select_Nuke_Transition
        (Target_Is_HTTP        => Stabbypossum_String_Helpers.Is_HTTP_URL (Instance),
         Target_Host           => Host,
         Local_Host            => Local_Host,
         Requested_Nuked       => Nuked,
         Manually_Blocked      => Manual_Before,
         Automatically_Blocked => Auto_Before);

      case Transition is
         when Stabbypossum_Instance_Health_Helpers.Reject_Nuke_Target =>
            Result := -3;
         when Stabbypossum_Instance_Health_Helpers.Keep_Nuke_State =>
            if Nuked then
               Result :=
                 (if Stabbypossum_FS.Delete_File_Under (Base, Opaque)
                    and then Stabbypossum_FS.Delete_File_Under (Base, Counter)
                    and then Stabbypossum_FS.Delete_File_Under (Base, Passed)
                  then 0 else -1);
            else
               Result := 0;
            end if;
         when Stabbypossum_Instance_Health_Helpers.Create_Manual_Block =>
            if Stabbypossum_FS.Write_Exact_Text_File_Under (Base, Manual, Host)
              and then Stabbypossum_FS.Delete_File_Under (Base, Automatic)
              and then Stabbypossum_FS.Delete_File_Under (Base, Opaque)
              and then Stabbypossum_FS.Delete_File_Under (Base, Counter)
              and then Stabbypossum_FS.Delete_File_Under (Base, Passed)
            then Result := 0; else Result := -1; end if;
         when Stabbypossum_Instance_Health_Helpers.Remove_Manual_Block =>
            if Stabbypossum_FS.Delete_File_Under (Base, Manual)
              and then Stabbypossum_FS.Delete_File_Under (Base, Counter)
            then Result := 0; else Result := -1; end if;
      end case;

      Stabbypossum_Log.Debug_XULF
        (Context => "instance_policy.nuke",
         Event   => "transition-result",
         Reason  =>
           (if Result = 0 then "requested-state-applied"
            elsif Result = -3 then "invalid-or-local-target"
            else "filesystem-operation-failed"),
         File    => "src/storage/stabbypossum_instance_auto_block.adb",
         Line    => 1,
         Site    => "xulf-31cb8b09-ff04-47bc-842e-d51380bc3180",
         Extra   =>
           Stabbypossum_Log.Field ("action", Transition_Name)
           & Stabbypossum_Log.Field ("instance", Instance)
           & Stabbypossum_Log.Field ("host", Host)
           & Stabbypossum_Log.Field ("local-host", Local_Host)
           & Stabbypossum_Log.Field ("requested-nuked", Boolean'Image (Nuked))
           & Stabbypossum_Log.Field ("manual-before", Boolean'Image (Manual_Before))
           & Stabbypossum_Log.Field ("automatic-before", Boolean'Image (Auto_Before))
           & Stabbypossum_Log.Field
             ("manual-after", Boolean'Image (Stabbypossum_FS.Exists_Under (Base, Manual)))
           & Stabbypossum_Log.Field
             ("automatic-after",
              Boolean'Image (Stabbypossum_FS.Exists_Under (Base, Automatic)))
           & Stabbypossum_Log.Field ("result", Result)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,instance,host,local-host,requested-nuked,manual-before,"
           & "automatic-before,manual-after,automatic-after,result,retry");

      State_Mutex.Release;
      Locked := False;
      return Result;
   exception
      when others =>
         if Locked then
            State_Mutex.Release;
         end if;
         return -1;
   end Set_Nuked;

   function Is_Manually_Blocked
     (Base : String;
      Host : String) return Boolean
   is
   begin
      return Base /= "" and then Host /= ""
        and then Stabbypossum_FS.Exists_Under (Base, Manual_Path (Base, Host));
   end Is_Manually_Blocked;

   function Is_Automatically_Blocked
     (Base : String;
      Host : String) return Boolean
   is
   begin
      return Base /= "" and then Host /= ""
        and then Stabbypossum_FS.Exists_Under (Base, Auto_Path (Base, Host));
   end Is_Automatically_Blocked;

   function Is_Blocked
     (Base : String;
      Host : String) return Boolean
   is
   begin
      return Is_Manually_Blocked (Base, Host)
        or else Is_Automatically_Blocked (Base, Host);
   end Is_Blocked;

   function Is_Opaque
     (Base : String;
      Host : String) return Boolean
   is
   begin
      return Base /= "" and then Host /= ""
        and then Stabbypossum_FS.Exists_Under (Base, Opaque_Path (Base, Host));
   end Is_Opaque;

   function Is_Administratively_Passed
     (Base : String;
      Host : String) return Boolean
   is
   begin
      return Base /= "" and then Host /= ""
        and then Stabbypossum_FS.Exists_Under (Base, Pass_Path (Base, Host));
   end Is_Administratively_Passed;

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
            Line    => 1,
            Site    => "xulf-9e2c4a71-0d53-41b8-8f26-4c07be13da95",
            Extra   =>
              Stabbypossum_Log.Field ("state", Automatic_State'Image (State)),
            Required_Fields => "state");
      end if;
   end Note_Sweep;

   procedure Map_Hosts_In_State
     (Base    : String;
      State   : Automatic_State;
      Limit   : Natural;
      Visited : out Natural;
      Visit   : not null access procedure (Host : String))
   is
      Dir : constant String :=
        Ada.Directories.Compose
          (Base,
           (case State is
              when Blocked_Automatically => "auto-block",
              when Opaque_Instance       => "opaque-instance"));
      Seen : Natural := 0;

      --  An automatic block keeps the hostname as the whole of the
      --  file; an opaque record keeps a small JSON object around it,
      --  because that one also carries what each probe answered.
      function Host_Of (Path : String) return String is
         Raw     : Unbounded_String;
         Read_OK : Boolean := False;
      begin
         Stabbypossum_FS.Read_Exact_File_Under (Base, Path, Raw, Read_OK);

         if not Read_OK then
            return "";
         end if;

         case State is
            when Blocked_Automatically =>
               --  Everything at or below a space goes from both ends,
               --  not just spaces: a file written by anything other
               --  than this program ends with a newline, and Ada's
               --  Trim leaves that where it is.  A host with a newline
               --  stuck to it reaches nobody while looking in the log
               --  exactly like one that did.
               declare
                  Text  : constant String := To_String (Raw);
                  First : Natural := Text'First;
                  Last  : Natural := Text'Last;
               begin
                  while First <= Last and then Text (First) <= ' ' loop
                     First := First + 1;
                  end loop;

                  while Last >= First and then Text (Last) <= ' ' loop
                     Last := Last - 1;
                  end loop;

                  return Text (First .. Last);
               end;
            when Opaque_Instance =>
               declare
                  Record_JSON : constant Stabbypossum_JSON.Value :=
                    Stabbypossum_JSON.Read (To_String (Raw));
               begin
                  if Stabbypossum_JSON.Kind (Record_JSON)
                    /= Stabbypossum_JSON.Object_Value
                    or else not Stabbypossum_JSON.Has_Field (Record_JSON, "host")
                  then
                     return "";
                  end if;

                  return Stabbypossum_JSON.Get (Record_JSON, "host");
               end;
         end case;
      exception
         --  One unreadable record must not stop the sweep: the rest of
         --  the list still deserves to be checked.
         when others =>
            return "";
      end Host_Of;

      procedure Consider (Path : String) is
      begin
         if Seen >= Limit then
            return;
         end if;

         declare
            Host : constant String := Host_Of (Path);
         begin
            if Host /= "" then
               Seen := Seen + 1;
               Visit (Host);
            end if;
         end;
      end Consider;
   begin
      Visited := 0;

      if Base = "" or else Limit = 0
        or else not Stabbypossum_FS.Exists_Under (Base, Dir)
      then
         return;
      end if;

      Stabbypossum_FS.Map_Immediate_Files_Under (Dir, Consider'Access);
      Visited := Seen;
   exception
      --  The sweep must not take the worker down with it, but it must
      --  not disappear either: this is the only road back for an
      --  instance we are holding, and a sweep that stops half way
      --  leaves the rest of the list unasked until tomorrow.
      when others =>
         Visited := Seen;
         Stabbypossum_Log.Error_XULF
           (Context => "instance_policy.reconcile",
            Event   => "sweep-interrupted",
            Reason  => "enumeration-raised",
            File    => "src/storage/stabbypossum_instance_auto_block.adb",
            Line    => 1,
            Site    => "xulf-b4e07a93-6c21-4f58-9d3a-1e85c0f7d2b6",
            Extra   =>
              Stabbypossum_Log.Field ("state", Automatic_State'Image (State))
              & Stabbypossum_Log.Field ("reached", Seen)
              & Stabbypossum_Log.Field ("limit", Limit),
            Required_Fields => "state,reached,limit");
   end Map_Hosts_In_State;
end Stabbypossum_Instance_Auto_Block;
