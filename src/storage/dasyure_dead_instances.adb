with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Task_Attributes;
with Interfaces.C;

with GNAT.MD5;

with Dasyure_Dead_Instance_Helpers;
with Dasyure_FS;
with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Log;
with Dasyure_Policy_Levels;
with Dasyure_Remote_Policy_Rows;
with Dasyure_URL_Helpers;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Dasyure_Dead_Instances is

   use Ada.Strings.Unbounded;
   use type Dasyure_FS.Bounded_Read_Status;
   use type Dasyure_Dead_Instance_Helpers.Failure_Step;
   package Helpers renames Dasyure_Dead_Instance_Helpers;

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

   package Unrecorded_Flag is new Ada.Task_Attributes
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

   --  The folder of the register this replaced, read once by Migrate.
   function Dead_Dir (Base : String) return String is
     (Ada.Directories.Compose (Root (Base), "dead"));

   function Suspect_Path (Base, Host : String) return String is
     (Ada.Directories.Compose
        (Suspect_Dir (Base), GNAT.MD5.Digest (Host) & ".json"));

   --  The weekly probe's marker, gone with the probe.
   function Probe_Marker (Base : String) return String is
     (Ada.Directories.Compose (Root (Base), "last-probe"));

   function Authority_Of (URL_Or_Host : String) return String is
   begin
      if URL_Or_Host'Length = 0
        or else URL_Or_Host'Length > Dasyure_URL_Helpers.Max_URL_Length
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
           (Dasyure_URL_Helpers.Hostname_From_URL (Copy));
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
         return Dasyure_URL_Helpers.Normalize_Host (Copy);
      end;
   exception
      when others =>
         return "";
   end Host_Of;

   procedure Configure (Base : String; Days : Natural) is
   begin
      Settings.Set (Base, Helpers.Effective_Days (Days));
   end Configure;

   procedure Log_Store_Failure (Action, Host : String);

   --  The row file is looked for before it is read: almost no host has one.
   function Is_Dead (URL_Or_Host : String) return Boolean is
      package Rows renames Dasyure_Remote_Policy_Rows;
      Base : constant String := Settings.Base;
      Host : constant String := Host_Of (URL_Or_Host);
      Item : Rows.Row;
   begin
      return Base /= "" and then Host /= ""
        and then Dasyure_FS.Exists_Under
          (Base, Ada.Directories.Compose
             (Rows.Instance_Table (Base), GNAT.MD5.Digest (Host) & ".json"))
        and then Rows.Active (Base, Rows.Instance_Table (Base), Host, Item)
        and then To_String (Item.Origin) = Rows.Origin_Missing_Host;
   exception
      when others =>
         return False;
   end Is_Dead;

   --  The row a host earns, as the administrator would write it; a host
   --  that has a row of any kind keeps it.
   procedure Flag_Missing (Base, Host, Reason : String) is
      package Rows renames Dasyure_Remote_Policy_Rows;
      Table : constant String := Rows.Instance_Table (Base);
      Item  : Rows.Row;
   begin
      if Rows.Find (Base, Table, Host, Item) then
         return;
      end if;
      if Rows.Put (Base, Table, Host,
                   Level    => Dasyure_Policy_Levels.None,
                   Origin   => Rows.Origin_Missing_Host,
                   Instance => True)
      then
         Dasyure_Log.Warn_XULF
           (Context => "instance.dead",
            Event   => "flagged",
            Reason  => "missing-host",
            File    => "src/storage/dasyure_dead_instances.adb",
            Line    => 1,
            Site    => "xulf-0b7d2f94-3e61-4a8c-b5f2-9c4e1a6d8073",
            Extra   =>
              Dasyure_Log.Field ("host", Host)
              & Dasyure_Log.Field ("last-reason", Reason)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "host,last-reason,retry");
      else
         Log_Store_Failure ("flag-missing-host", Host);
      end if;
   end Flag_Missing;

   function Load (Base, Path : String) return Value is
      Raw    : Unbounded_String;
      Status : Dasyure_FS.Bounded_Read_Status;
   begin
      Dasyure_FS.Read_Exact_File_Under
        (Base, Path, Max_Record_Bytes, Raw, Status);
      if Status /= Dasyure_FS.Read_Succeeded then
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
      return Dasyure_FS.Create_Path_Under (Base, Directory)
        and then Dasyure_FS.Write_Text_File_Under (Base, Path, Write (Item));
   exception
      when others =>
         return False;
   end Store;

   procedure Log_Store_Failure (Action, Host : String) is
   begin
      Dasyure_Log.Error_XULF
        (Context => "instance.dead",
         Event   => "store-failed",
         Reason  => "register-not-written",
         File    => "src/storage/dasyure_dead_instances.adb",
         Line    => 1,
         Site    => "xulf-5c1e8a3d-7b29-4f06-9d4a-2e6f0b8c3a71",
         Extra   =>
           Dasyure_Log.Field ("action", Action)
           & Dasyure_Log.Field ("host", Host)
           & Dasyure_Log.Field ("retry", "true"),
         Required_Fields => "action,host,retry");
   end Log_Store_Failure;

   procedure Record_Failure (URL : String; Reason : String) is
      Base      : constant String := Settings.Base;
      Host      : constant String := Host_Of (URL);
      Authority : constant String := Authority_Of (URL);
      Seized    : Boolean := False;
   begin
      if Unrecorded_Flag.Value then
         return;
      end if;
      if Base = "" or else Host = "" then
         return;
      end if;
      Gate.Seize;
      Seized := True;

      if Is_Dead (Host) then
         Gate.Release;
         return;
      end if;

      declare
         Suspect     : constant String := Suspect_Path (Base, Host);
         Has_Suspect : constant Boolean :=
           Dasyure_FS.Exists_Under (Base, Suspect);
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
            --  The suspicion has done its work: the row says the rest.
            Flag_Missing (Base, Host, Reason);
            if Has_Suspect
              and then not Dasyure_FS.Delete_File_Under (Base, Suspect)
            then
               Log_Store_Failure ("clear-suspect", Host);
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
      if Unrecorded_Flag.Value then
         return;
      end if;
      if Base = "" or else Host = ""
        or else not Dasyure_FS.Exists_Under (Base, Suspect_Path (Base, Host))
      then
         return;
      end if;
      Gate.Seize;
      Seized := True;
      if not Dasyure_FS.Delete_File_Under (Base, Suspect_Path (Base, Host))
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

   procedure Set_Unrecorded (On : Boolean) is
   begin
      Unrecorded_Flag.Set_Value (On);
   end Set_Unrecorded;

   function Unrecorded return Boolean is (Unrecorded_Flag.Value);

   procedure Migrate (Config : Dasyure_Server_Config.Server_Config) is
      Base : constant String := Settings.Base;
      Left : Natural := 0;

      procedure Visit (Path : String) is
         Item : constant Value := Load (Base, Path);
         Host : constant String := String_Field (Item, "host");
      begin
         if Host /= "" then
            Flag_Missing (Base, Host, String_Field (Item, "last_reason", "dead"));
         end if;
         if not Dasyure_FS.Delete_File_Under (Base, Path) then
            Left := Left + 1;
         end if;
      exception
         when others =>
            Left := Left + 1;
      end Visit;
      pragma Unreferenced (Config);
   begin
      if Base = ""
        or else not Dasyure_FS.Exists_Under (Base, Dead_Dir (Base))
      then
         return;
      end if;
      if not Dasyure_FS.Scan_Immediate_Files_Under
          (Dead_Dir (Base), Visit'Access)
        or else Left > 0
      then
         Log_Store_Failure ("migrate-dead-folder", "n/a");
      else
         Dasyure_FS.Delete_Directory (Dead_Dir (Base));
      end if;
      if Dasyure_FS.Exists_Under (Base, Probe_Marker (Base))
        and then not Dasyure_FS.Delete_File_Under (Base, Probe_Marker (Base))
      then
         Log_Store_Failure ("migrate-probe-marker", "n/a");
      end if;
   end Migrate;

end Dasyure_Dead_Instances;
