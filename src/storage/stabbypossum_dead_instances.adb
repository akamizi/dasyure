with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Task_Attributes;
with Interfaces.C;

with GNAT.MD5;

with Stabbypossum_Dead_Instance_Helpers;
with Stabbypossum_FS;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_URL_Helpers;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Dead_Instances is

   use Ada.Strings.Unbounded;
   use type Stabbypossum_FS.Bounded_Read_Status;
   use type Stabbypossum_Dead_Instance_Helpers.Failure_Step;
   package Helpers renames Stabbypossum_Dead_Instance_Helpers;

   Schema : constant := 1;
   Max_Record_Bytes : constant := 4_096;

   protected Settings is
      procedure Set (Base : String; Days : Helpers.Threshold_Days);
      function Base return String;
      function Days return Helpers.Threshold_Days;
   private
      Stored_Base : Unbounded_String;
      Stored_Days : Helpers.Threshold_Days := Helpers.Default_Days;
   end Settings;

   protected body Settings is
      procedure Set (Base : String; Days : Helpers.Threshold_Days) is
      begin
         Stored_Base := To_Unbounded_String (Base);
         Stored_Days := Days;
      end Set;

      function Base return String is (To_String (Stored_Base));
      function Days return Helpers.Threshold_Days is (Stored_Days);
   end Settings;

   --  One writer at a time: a failure read, counted and written back by
   --  two tasks at once would lose one of them.
   protected Gate is
      entry Seize;
      procedure Release;
   private
      Busy : Boolean := False;
   end Gate;

   protected body Gate is
      entry Seize when not Busy is
      begin
         Busy := True;
      end Seize;

      procedure Release is
      begin
         Busy := False;
      end Release;
   end Gate;

   Ring_Size : constant := 64;
   type Logged_Slot is record
      Host : Unbounded_String;
      Day  : Natural := 0;
   end record;
   type Logged_Ring is array (1 .. Ring_Size) of Logged_Slot;

   protected Drop_Log is
      procedure Claim (Host : String; Day : Natural; Granted : out Boolean);
   private
      Slots : Logged_Ring;
      Next  : Positive := 1;
   end Drop_Log;

   protected body Drop_Log is
      procedure Claim (Host : String; Day : Natural; Granted : out Boolean) is
      begin
         for Slot of Slots loop
            if To_String (Slot.Host) = Host then
               Granted := Slot.Day /= Day;
               Slot.Day := Day;
               return;
            end if;
         end loop;
         Slots (Next) := (Host => To_Unbounded_String (Host), Day => Day);
         Next := (if Next = Ring_Size then 1 else Next + 1);
         Granted := True;
      end Claim;
   end Drop_Log;

   package Bypass_Flag is new Ada.Task_Attributes
     (Attribute => Boolean, Initial_Value => False);

   function Now_Seconds return Natural is
      Raw : constant Long_Long_Integer :=
        Long_Long_Integer
          (Interfaces.C.long'
             (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)));
   begin
      return (if Raw <= 0 then 0
              elsif Raw >= Long_Long_Integer (Natural'Last) then Natural'Last
              else Natural (Raw));
   exception
      when others =>
         return 0;
   end Now_Seconds;

   function Root (Base : String) return String is
     (Ada.Directories.Compose (Base, "dead-instance"));

   function Suspect_Dir (Base : String) return String is
     (Ada.Directories.Compose (Root (Base), "suspect"));

   function Dead_Dir (Base : String) return String is
     (Ada.Directories.Compose (Root (Base), "dead"));

   function Suspect_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Suspect_Dir (Base), GNAT.MD5.Digest (Host) & ".json"));

   function Dead_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Dead_Dir (Base), GNAT.MD5.Digest (Host) & ".json"));

   function Probe_Marker (Base : String) return String is
     (Ada.Directories.Compose (Root (Base), "last-probe"));

   function Authority_Of (URL_Or_Host : String) return String is
   begin
      if URL_Or_Host'Length = 0
        or else URL_Or_Host'Length > Stabbypossum_URL_Helpers.Max_URL_Length
      then
         return "";
      end if;
      declare
         Copy : constant String (1 .. URL_Or_Host'Length) := URL_Or_Host;
      begin
         --  A host name has no case; the port stays, it is where to knock.
         if Ada.Strings.Fixed.Index (Copy, "://") = 0 then
            return Ada.Characters.Handling.To_Lower (Copy);
         end if;
         return Ada.Characters.Handling.To_Lower
           (Stabbypossum_URL_Helpers.Hostname_From_URL (Copy));
      end;
   exception
      when others =>
         return "";
   end Authority_Of;

   function Host_Of (URL_Or_Host : String) return String is
      Authority : constant String := Authority_Of (URL_Or_Host);
   begin
      if Authority = "" then
         return "";
      end if;
      declare
         Copy : constant String (1 .. Authority'Length) := Authority;
      begin
         return Stabbypossum_URL_Helpers.Normalize_Host (Copy);
      end;
   exception
      when others =>
         return "";
   end Host_Of;

   procedure Configure (Base : String; Days : Natural) is
   begin
      Settings.Set (Base, Helpers.Effective_Days (Days));
   end Configure;

   function Is_Dead (URL_Or_Host : String) return Boolean is
      Base : constant String := Settings.Base;
      Host : constant String := Host_Of (URL_Or_Host);
   begin
      return Base /= "" and then Host /= ""
        and then Stabbypossum_FS.Exists_Under (Base, Dead_Path (Base, Host));
   exception
      when others =>
         return False;
   end Is_Dead;

   function Load (Base, Path : String) return Value is
      Raw    : Unbounded_String;
      Status : Stabbypossum_FS.Bounded_Read_Status;
   begin
      Stabbypossum_FS.Read_Exact_File_Under
        (Base, Path, Max_Record_Bytes, Raw, Status);
      if Status /= Stabbypossum_FS.Read_Succeeded then
         return Create_Object;
      end if;
      declare
         Item : constant Value := Read (To_String (Raw));
      begin
         return (if Kind (Item) = Object_Value then Item else Create_Object);
      end;
   exception
      when others =>
         return Create_Object;
   end Load;

   function Store (Base, Directory, Path : String; Item : Value) return Boolean
   is
   begin
      return Stabbypossum_FS.Create_Path_Under (Base, Directory)
        and then Stabbypossum_FS.Write_Text_File_Under (Base, Path, Write (Item));
   exception
      when others =>
         return False;
   end Store;

   procedure Log_Store_Failure (Action, Host : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "instance.dead",
         Event   => "store-failed",
         Reason  => "register-not-written",
         File    => "src/storage/stabbypossum_dead_instances.adb",
         Line    => 1,
         Site    => "xulf-5c1e8a3d-7b29-4f06-9d4a-2e6f0b8c3a71",
         Extra   =>
           Stabbypossum_Log.Field ("action", Action)
           & Stabbypossum_Log.Field ("host", Host)
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "action,host,retry");
   end Log_Store_Failure;

   procedure Record_Failure (URL : String; Reason : String) is
      Base      : constant String := Settings.Base;
      Host      : constant String := Host_Of (URL);
      Authority : constant String := Authority_Of (URL);
      Seized    : Boolean := False;
   begin
      if Base = "" or else Host = "" then
         return;
      end if;
      Gate.Seize;
      Seized := True;

      if Stabbypossum_FS.Exists_Under (Base, Dead_Path (Base, Host)) then
         Gate.Release;
         return;
      end if;

      declare
         Suspect     : constant String := Suspect_Path (Base, Host);
         Has_Suspect : constant Boolean :=
           Stabbypossum_FS.Exists_Under (Base, Suspect);
         Item        : Value :=
           (if Has_Suspect then Load (Base, Suspect) else Create_Object);
         Now         : constant Natural := Now_Seconds;
         First       : constant Natural :=
           Natural_Field (Item, "first_failure", Now);
         Failures    : constant Natural := Natural_Field (Item, "failures", 0);
         Step        : constant Helpers.Failure_Step :=
           Helpers.Decide_Failure
             (Has_Suspect   => Has_Suspect and then Has_Field (Item, "host"),
              First_Failure => Helpers.Epoch_Seconds (First),
              Now           => Helpers.Epoch_Seconds (Now),
              Days          => Settings.Days);
      begin
         Set_Field (Item, "schema", Integer'(Schema));
         Set_Field (Item, "host", Host);
         Set_Field (Item, "authority", Authority);
         Set_Field (Item, "first_failure",
                    (if Step = Helpers.Open_Suspect then Now else First));
         Set_Field (Item, "last_failure", Now);
         Set_Field (Item, "failures",
                    (if Step = Helpers.Open_Suspect then 1
                     elsif Failures = Natural'Last then Failures
                     else Failures + 1));
         Set_Field (Item, "last_reason", Reason);

         if Step = Helpers.Declare_Dead then
            Set_Field (Item, "dead_since", Now);
            if Store (Base, Dead_Dir (Base), Dead_Path (Base, Host), Item) then
               if not Stabbypossum_FS.Delete_File_Under (Base, Suspect) then
                  null;
               end if;
               Stabbypossum_Log.Warn_XULF
                 (Context => "instance.dead",
                  Event   => "declared",
                  Reason  => "unreachable-for-days",
                  File    => "src/storage/stabbypossum_dead_instances.adb",
                  Line    => 1,
                  Site    => "xulf-0b7d2f94-3e61-4a8c-b5f2-9c4e1a6d8073",
                  Extra   =>
                    Stabbypossum_Log.Field ("host", Host)
                    & Stabbypossum_Log.Field ("first-failure", First)
                    & Stabbypossum_Log.Field ("failures", Failures + 1)
                    & Stabbypossum_Log.Field ("last-reason", Reason)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "host,first-failure,failures,last-reason,retry");
            else
               Log_Store_Failure ("declare-dead", Host);
            end if;
         elsif not Store (Base, Suspect_Dir (Base), Suspect, Item) then
            Log_Store_Failure ("record-failure", Host);
         end if;
      end;
      Gate.Release;
   exception
      when others =>
         if Seized then
            Gate.Release;
         end if;
         Log_Store_Failure ("record-failure", Host);
   end Record_Failure;

   procedure Record_Answer (URL : String) is
      Base   : constant String := Settings.Base;
      Host   : constant String := Host_Of (URL);
      Seized : Boolean := False;
   begin
      if Base = "" or else Host = ""
        or else not Stabbypossum_FS.Exists_Under (Base, Suspect_Path (Base, Host))
      then
         return;
      end if;
      Gate.Seize;
      Seized := True;
      if not Stabbypossum_FS.Delete_File_Under (Base, Suspect_Path (Base, Host))
      then
         Log_Store_Failure ("clear-suspect", Host);
      end if;
      Gate.Release;
   exception
      when others =>
         if Seized then
            Gate.Release;
         end if;
         Log_Store_Failure ("clear-suspect", Host);
   end Record_Answer;

   function Resurrect (URL_Or_Host : String; Cause : String) return Boolean is
      Base   : constant String := Settings.Base;
      Host   : constant String := Host_Of (URL_Or_Host);
      Seized : Boolean := False;
      Was    : Boolean := False;
   begin
      if Base = "" or else Host = ""
        or else not Stabbypossum_FS.Exists_Under (Base, Dead_Path (Base, Host))
      then
         return False;
      end if;
      Gate.Seize;
      Seized := True;
      Was := Stabbypossum_FS.Delete_File_Under (Base, Dead_Path (Base, Host));
      if Stabbypossum_FS.Exists_Under (Base, Suspect_Path (Base, Host))
        and then not Stabbypossum_FS.Delete_File_Under
          (Base, Suspect_Path (Base, Host))
      then
         null;
      end if;
      Gate.Release;
      Seized := False;

      if Was then
         Stabbypossum_Log.Info_XULF
           (Context => "instance.dead",
            Event   => "resurrected",
            Reason  => Cause,
            File    => "src/storage/stabbypossum_dead_instances.adb",
            Line    => 1,
            Site    => "xulf-7e3a9c15-6d82-4b40-a1f7-3b5d8e2c9f06",
            Extra   =>
              Stabbypossum_Log.Field ("host", Host)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "host,retry");
      else
         Log_Store_Failure ("resurrect", Host);
      end if;
      return Was;
   exception
      when others =>
         if Seized then
            Gate.Release;
         end if;
         Log_Store_Failure ("resurrect", Host);
         return False;
   end Resurrect;

   function Declare_Dead (URL_Or_Host : String; Cause : String) return Boolean
   is
      Base   : constant String := Settings.Base;
      Host   : constant String := Host_Of (URL_Or_Host);
      Now    : constant Natural := Now_Seconds;
      Item   : Value := Create_Object;
      Seized : Boolean := False;
      Stored : Boolean := False;
   begin
      if Base = "" or else Host = "" then
         return False;
      end if;
      Set_Field (Item, "schema", Integer'(Schema));
      Set_Field (Item, "host", Host);
      Set_Field (Item, "authority", Authority_Of (URL_Or_Host));
      Set_Field (Item, "first_failure", Now);
      Set_Field (Item, "last_failure", Now);
      Set_Field (Item, "failures", 0);
      Set_Field (Item, "last_reason", Cause);
      Set_Field (Item, "dead_since", Now);

      Gate.Seize;
      Seized := True;
      Stored := Store (Base, Dead_Dir (Base), Dead_Path (Base, Host), Item);
      if Stored
        and then Stabbypossum_FS.Exists_Under (Base, Suspect_Path (Base, Host))
        and then not Stabbypossum_FS.Delete_File_Under
          (Base, Suspect_Path (Base, Host))
      then
         null;
      end if;
      Gate.Release;
      Seized := False;

      if Stored then
         Stabbypossum_Log.Info_XULF
           (Context => "instance.dead",
            Event   => "declared",
            Reason  => Cause,
            File    => "src/storage/stabbypossum_dead_instances.adb",
            Line    => 1,
            Site    => "xulf-2d9f6b40-1a37-4c85-8e0b-6f4a2c7d1e59",
            Extra   =>
              Stabbypossum_Log.Field ("host", Host)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "host,retry");
      else
         Log_Store_Failure ("declare-dead", Host);
      end if;
      return Stored;
   exception
      when others =>
         if Seized then
            Gate.Release;
         end if;
         Log_Store_Failure ("declare-dead", Host);
         return False;
   end Declare_Dead;

   function Scan_Dead
     (Process : not null access procedure (Item : Dead_Host)) return Boolean
   is
      Base    : constant String := Settings.Base;
      Read_OK : Boolean := True;

      procedure Visit (Path : String) is
         Item : constant Value := Load (Base, Path);
         Host : constant String := String_Field (Item, "host");
      begin
         if Host = "" then
            Read_OK := False;
            return;
         end if;
         Process
           ((Host      => To_Unbounded_String (Host),
             Authority => To_Unbounded_String
               (String_Field (Item, "authority", Host)),
             Reason    => To_Unbounded_String
               (String_Field (Item, "last_reason")),
             Since     => Natural_Field (Item, "dead_since", 0),
             Failures  => Natural_Field (Item, "failures", 0)));
      exception
         when others =>
            Read_OK := False;
      end Visit;
   begin
      if Base = "" then
         return False;
      elsif not Stabbypossum_FS.Exists_Under (Base, Dead_Dir (Base)) then
         return True;
      end if;
      return Stabbypossum_FS.Scan_Immediate_Files_Under
          (Dead_Dir (Base), Visit'Access)
        and then Read_OK;
   exception
      when others =>
         return False;
   end Scan_Dead;

   function Should_Log_Drop (Host : String) return Boolean is
      Granted : Boolean;
   begin
      Drop_Log.Claim (Host_Of (Host), Now_Seconds / Helpers.Seconds_Per_Day,
                      Granted);
      return Granted;
   end Should_Log_Drop;

   procedure Set_Bypass (On : Boolean) is
   begin
      Bypass_Flag.Set_Value (On);
   end Set_Bypass;

   function Bypassed return Boolean is (Bypass_Flag.Value);

   function Seconds_Since_Probe return Stabbypossum_Sweep_Schedule.Clock_Seconds
   is
      Never : constant Stabbypossum_Sweep_Schedule.Clock_Seconds :=
        Stabbypossum_Sweep_Schedule.Clock_Seconds'Last;
      Base  : constant String := Settings.Base;
      Raw   : Unbounded_String;
      Got   : Boolean := False;
   begin
      if Base = "" then
         return 0;
      end if;
      Stabbypossum_FS.Read_Exact_File_Under (Base, Probe_Marker (Base), Raw, Got);
      if not Got then
         return Never;
      end if;
      declare
         Then_At : constant Long_Long_Integer :=
           Long_Long_Integer'Value
             (Ada.Strings.Fixed.Trim (To_String (Raw), Ada.Strings.Both));
      begin
         if Then_At < 0
           or else Then_At > Stabbypossum_Sweep_Schedule.Epoch_Seconds'Last
         then
            return Never;
         end if;
         return Stabbypossum_Sweep_Schedule.Elapsed
           (Stabbypossum_Sweep_Schedule.Epoch_Seconds (Then_At),
            Stabbypossum_Sweep_Schedule.Epoch_Seconds (Now_Seconds));
      end;
   exception
      --  A marker we cannot read means we cannot tell when we last
      --  probed, and probing is the safe answer.
      when others =>
         return Never;
   end Seconds_Since_Probe;

   procedure Note_Probe is
      Base : constant String := Settings.Base;
   begin
      if Base = "" then
         return;
      end if;
      if not
        (Stabbypossum_FS.Create_Path_Under (Base, Root (Base))
         and then Stabbypossum_FS.Write_Text_File_Under
           (Base, Probe_Marker (Base),
            Ada.Strings.Fixed.Trim
              (Natural'Image (Now_Seconds), Ada.Strings.Both)))
      then
         Log_Store_Failure ("note-probe", "n/a");
      end if;
   end Note_Probe;

end Stabbypossum_Dead_Instances;
