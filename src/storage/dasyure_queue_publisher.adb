with Ada.Strings.Unbounded;
with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Exceptions;
with Ada.Strings.Fixed;

with GNAT.SHA256;

with Dasyure_Durable_Spool.V2;
with Dasyure_Local_Delivery_Emission_Helpers;
with Dasyure_Log;
with Dasyure_Spool_Envelope_Helpers;
with Dasyure_Spool_Helpers;
with Dasyure_Spool_V2_Runtime;
with Dasyure_URL_Helpers;

package body Dasyure_Queue_Publisher is
   use Ada.Strings.Unbounded;
   use Dasyure_JSON;
   use type Ada.Calendar.Time;
   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_Durable_Spool.V2.Open_Status;
   use type Dasyure_Durable_Spool.V2.Publication_Status;
   use type Dasyure_Spool_Envelope_Helpers.Job_Kind;
   use type Dasyure_Spool_Envelope_Helpers.Queue_Scope;


   subtype V2_Publication_Status is
     Dasyure_Durable_Spool.V2.Publication_Status;

   --  Every publication opens its queue from the disk.  The handles used
   --  to be kept, one per partition, in a protected object that every
   --  publisher of the process went through in turn: a copy of what the
   --  disk says, and a lock the operating system already provides.
   package V2_Runtime is
      procedure Publish
        (Base          : String;
         Scope         : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
         Queue_UID     : String;
         Kind          : Dasyure_Spool_Envelope_Helpers.Job_Kind;
         Principal_UID : String;
         Data          : Dasyure_JSON.Value;
         Logical_ID    : String;
         Due_Us        : Dasyure_Spool_Helpers.V2_Timestamp;
         Status        : out V2_Publication_Status;
         Source        : Dasyure_Spool_Envelope_Helpers.Envelope_Source :=
           Dasyure_Spool_Envelope_Helpers.Internal_Source;
         Verified_Key_ID : String := "");
      procedure Publish_Raw
        (Base            : String;
         Scope           : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
         Queue_UID       : String;
         Raw_Body        : String;
         Request         : Dasyure_JSON.Value;
         Verified_Key_ID : String;
         Logical_ID      : String;
         Due_Us          : Dasyure_Spool_Helpers.V2_Timestamp;
         Status          : out V2_Publication_Status);
      procedure Publish_Local
        (Base          : String;
         Queue_UID     : String;
         Timeline      : Dasyure_Spool_Helpers.V2_Local_Timeline;
         Data          : Dasyure_JSON.Value;
         Logical_ID    : String;
         Due_Us        : Dasyure_Spool_Helpers.V2_Timestamp;
         Status        : out V2_Publication_Status;
         Kind          : Dasyure_Spool_Envelope_Helpers.Job_Kind :=
           Dasyure_Spool_Envelope_Helpers.Local_Delivery_Job);
   end V2_Runtime;

   package body V2_Runtime is
      function Open_Failure
        (Open_Result : Dasyure_Durable_Spool.V2.Open_Status)
         return V2_Publication_Status is
        (if Open_Result = Dasyure_Durable_Spool.V2.Queue_Ambiguous
         then Dasyure_Durable_Spool.V2.Ambiguous_IO
         else Dasyure_Durable_Spool.V2.IO_Failure);

      procedure Publish
        (Base          : String;
         Scope         : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
         Queue_UID     : String;
         Kind          : Dasyure_Spool_Envelope_Helpers.Job_Kind;
         Principal_UID : String;
         Data          : Dasyure_JSON.Value;
         Logical_ID    : String;
         Due_Us        : Dasyure_Spool_Helpers.V2_Timestamp;
         Status        : out V2_Publication_Status;
         Source        : Dasyure_Spool_Envelope_Helpers.Envelope_Source :=
           Dasyure_Spool_Envelope_Helpers.Internal_Source;
         Verified_Key_ID : String := "")
      is
         Queue : Dasyure_Durable_Spool.V2.Queue_Handle;
         Open_Result : Dasyure_Durable_Spool.V2.Open_Status;
         Ignored_ID : Unbounded_String;
      begin
         Dasyure_Durable_Spool.V2.Open_Queue
           (Base       => Base,
            Scope      => Scope,
            UID        => Queue_UID,
            Generation => Dasyure_Spool_V2_Runtime.Generation,
            Now_Us     => Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
            Queue      => Queue,
            Status     => Open_Result);
         if Open_Result /= Dasyure_Durable_Spool.V2.Queue_Ready then
            Status := Open_Failure (Open_Result);
            return;
         end if;
         Dasyure_Durable_Spool.V2.Publish_Canonical
           (Queue           => Queue,
            Kind            => Kind,
            Principal_UID   => Principal_UID,
            Data            => Data,
            Logical_ID      => Logical_ID,
            Due_Us          => Due_Us,
            Source          => Source,
            Verified_Key_ID => Verified_Key_ID,
            Queue_ID        => Ignored_ID,
            Status          => Status);
      exception
         when others =>
            Status := Dasyure_Durable_Spool.V2.IO_Failure;
      end Publish;

      procedure Publish_Local
        (Base          : String;
         Queue_UID     : String;
         Timeline      : Dasyure_Spool_Helpers.V2_Local_Timeline;
         Data          : Dasyure_JSON.Value;
         Logical_ID    : String;
         Due_Us        : Dasyure_Spool_Helpers.V2_Timestamp;
         Status        : out V2_Publication_Status;
         Kind          : Dasyure_Spool_Envelope_Helpers.Job_Kind :=
           Dasyure_Spool_Envelope_Helpers.Local_Delivery_Job)
      is
         Queue : Dasyure_Durable_Spool.V2.Queue_Handle;
         Open_Result : Dasyure_Durable_Spool.V2.Open_Status;
         Ignored_ID : Unbounded_String;
      begin
         Dasyure_Durable_Spool.V2.Open_Local_Queue
           (Base       => Base,
            UID        => Queue_UID,
            Timeline   => Timeline,
            Generation => Dasyure_Spool_V2_Runtime.Generation,
            Now_Us     => Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
            Queue      => Queue,
            Status     => Open_Result);
         if Open_Result /= Dasyure_Durable_Spool.V2.Queue_Ready then
            Status := Open_Failure (Open_Result);
            return;
         end if;
         Dasyure_Durable_Spool.V2.Publish_Canonical
           (Queue         => Queue,
            Kind          => Kind,
            Principal_UID => Queue_UID,
            Data          => Data,
            Logical_ID    => Logical_ID,
            Due_Us        => Due_Us,
            Source        => Dasyure_Spool_Envelope_Helpers.Internal_Source,
            Queue_ID      => Ignored_ID,
            Status        => Status);
      exception
         when others =>
            Status := Dasyure_Durable_Spool.V2.IO_Failure;
      end Publish_Local;

      procedure Publish_Raw
        (Base            : String;
         Scope           : Dasyure_Spool_Envelope_Helpers.Queue_Scope;
         Queue_UID       : String;
         Raw_Body        : String;
         Request         : Dasyure_JSON.Value;
         Verified_Key_ID : String;
         Logical_ID      : String;
         Due_Us          : Dasyure_Spool_Helpers.V2_Timestamp;
         Status          : out V2_Publication_Status)
      is
         Queue : Dasyure_Durable_Spool.V2.Queue_Handle;
         Open_Result : Dasyure_Durable_Spool.V2.Open_Status;
         Ignored_ID : Unbounded_String;
      begin
         Dasyure_Durable_Spool.V2.Open_Queue
           (Base       => Base,
            Scope      => Scope,
            UID        => Queue_UID,
            Generation => Dasyure_Spool_V2_Runtime.Generation,
            Now_Us     => Dasyure_Durable_Spool.V2.Current_Unix_Microseconds,
            Queue      => Queue,
            Status     => Open_Result);
         if Open_Result /= Dasyure_Durable_Spool.V2.Queue_Ready then
            Status := Open_Failure (Open_Result);
            return;
         end if;
         Dasyure_Durable_Spool.V2.Publish_Verified_Input_Raw
           (Queue           => Queue,
            Raw_Body        => Raw_Body,
            Safe_Request    => Request,
            Content_Type    => String'(Dasyure_JSON.Get (Request, "content-type")),
            Verified_Key_ID => Verified_Key_ID,
            Logical_ID      => Logical_ID,
            Due_Us          => Due_Us,
            Queue_ID        => Ignored_ID,
            Status          => Status);
      exception
         when others =>
            Status := Dasyure_Durable_Spool.V2.IO_Failure;
      end Publish_Raw;
   end V2_Runtime;

   function V2_Due_After
     (Forward_Seconds : Natural)
      return Dasyure_Spool_Helpers.V2_Timestamp
   is
      Now : constant Dasyure_Spool_Helpers.V2_Timestamp :=
        Dasyure_Durable_Spool.V2.Current_Unix_Microseconds;
      Seconds : constant Dasyure_Spool_Helpers.V2_Timestamp :=
        Dasyure_Spool_Helpers.V2_Timestamp (Forward_Seconds);
   begin
      if Seconds > Dasyure_Spool_Helpers.V2_Timestamp'Last / 1_000_000
        or else Seconds * 1_000_000 >
          Dasyure_Spool_Helpers.V2_Timestamp'Last - Now
      then
         return Dasyure_Spool_Helpers.V2_Timestamp'Last;
      end if;
      return Now + Seconds * 1_000_000;
   end V2_Due_After;

   function Published_OK (Status : V2_Publication_Status) return Boolean is
     (Status in Dasyure_Durable_Spool.V2.Published
        | Dasyure_Durable_Spool.V2.Already_Present);

   procedure Publish_Verified_Input
     (Base            : String;
      UID             : String;
      Raw_Body        : String;
      Request         : Dasyure_JSON.Value;
      Verified_Key_ID : String;
      Activity_ID     : String;
      Status          : out Verified_Input_Status;
      Hold_Seconds    : Natural := 0)
   is
      Scope : constant Dasyure_Spool_Envelope_Helpers.Queue_Scope :=
        (if UID = "" then Dasyure_Spool_Envelope_Helpers.Global_Scope
         else Dasyure_Spool_Envelope_Helpers.User_Scope);
      Logical_Digest : constant GNAT.SHA256.Message_Digest :=
        (if Activity_ID /= "" then
           GNAT.SHA256.Digest
             ("input" & ASCII.NUL & Verified_Key_ID & ASCII.NUL
              & Activity_ID)
         else
           GNAT.SHA256.Digest
             ("input-raw" & ASCII.NUL & Verified_Key_ID & ASCII.NUL
              & String'(GNAT.SHA256.Digest (Raw_Body))));
      Result : V2_Publication_Status;
   begin
      V2_Runtime.Publish_Raw
        (Base, Scope, UID, Raw_Body, Request, Verified_Key_ID,
         String (Logical_Digest), V2_Due_After (Hold_Seconds), Result);
      case Result is
         when Dasyure_Durable_Spool.V2.Published =>
            Status := Input_Published;
         when Dasyure_Durable_Spool.V2.Already_Present =>
            Status := Input_Already_Present;
         when Dasyure_Durable_Spool.V2.Previously_Quarantined =>
            Status := Input_Previously_Quarantined;
         when Dasyure_Durable_Spool.V2.Invalid_Input =>
            Status := Input_Invalid;
         when Dasyure_Durable_Spool.V2.Too_Large =>
            Status := Input_Too_Large;
         when Dasyure_Durable_Spool.V2.Admission_Source_Full =>
            Status := Input_Source_Full;
         when Dasyure_Durable_Spool.V2.Admission_Global_Full =>
            Status := Input_Global_Full;
         when Dasyure_Durable_Spool.V2.IO_Failure =>
            Status := Input_IO_Failure;
         when Dasyure_Durable_Spool.V2.Ambiguous_IO =>
            Status := Input_Ambiguous_IO;
         when Dasyure_Durable_Spool.V2.Try_Again =>
            Status := Input_Try_Again;
         when Dasyure_Durable_Spool.V2.Spool_Starting =>
            Status := Input_Spool_Starting;
      end case;
   exception
      when others =>
         Status := Input_IO_Failure;
   end Publish_Verified_Input;

   function Publish_Input_Child
     (Base            : String;
      UID             : String;
      Parent_Job_ID   : String;
      Message         : Dasyure_JSON.Value;
      Request         : Dasyure_JSON.Value;
      Verified_Key_ID : String) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("input-child" & ASCII.NUL & Parent_Job_ID & ASCII.NUL & UID);
      Stable_ID : constant String := String (Digest);
   begin
      Dasyure_JSON.Set_Field (Data, "message", Message);
      Dasyure_JSON.Set_Field (Data, "req", Request);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.User_Scope, UID,
         Dasyure_Spool_Envelope_Helpers.Input_Job, UID, Data, Stable_ID,
         V2_Due_After (0), Status,
         Dasyure_Spool_Envelope_Helpers.ActivityPub_Derived_Source,
         Verified_Key_ID);
      return Published_OK (Status);
   exception
      when others =>
         return False;
   end Publish_Input_Child;

   function Publish_Output
     (Base         : String;
      UID          : String;
      Signer_Actor : String;
      Message      : Dasyure_JSON.Value;
      Inbox        : String;
      P_Status     : Integer := 0;
      No_Retry     : Boolean := False;
      Target_Actor : String := "") return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Dasyure_JSON.Set_Field (Data, "message", Message);
      Dasyure_JSON.Set_Field (Data, "p_status", P_Status);
      Dasyure_JSON.Set_Field (Data, "no_retry", No_Retry);
      Dasyure_JSON.Set_Field (Data, "inbox", Inbox);
      Dasyure_JSON.Set_Field (Data, "target_actor", Target_Actor);
      Dasyure_JSON.Set_Field (Data, "keyid", Signer_Actor);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.Global_Scope, "",
         Dasyure_Spool_Envelope_Helpers.Output_Job, UID, Data, "",
         V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Output;

   function Publish_Audience
     (Base          : String;
      UID           : String;
      Signer_Actor  : String;
      Message       : Dasyure_JSON.Value;
      Inbox         : String;
      Door          : Natural;
      Reached       : Dasyure_JSON.Value;
      Parent_Job_ID : String) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("audience" & ASCII.NUL & Parent_Job_ID & ASCII.NUL & UID
           & ASCII.NUL & Natural'Image (Door));
   begin
      Dasyure_JSON.Set_Field (Data, "message", Message);
      Dasyure_JSON.Set_Field (Data, "p_status", Integer'(0));
      Dasyure_JSON.Set_Field (Data, "no_retry", True);
      Dasyure_JSON.Set_Field (Data, "inbox", Inbox);
      Dasyure_JSON.Set_Field (Data, "keyid", Signer_Actor);
      Dasyure_JSON.Set_Field (Data, "audience", True);
      Dasyure_JSON.Set_Field (Data, "door", Integer (Door));
      Dasyure_JSON.Set_Field (Data, "reached", Reached);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.Global_Scope, "",
         Dasyure_Spool_Envelope_Helpers.Output_Job, UID, Data,
         (if Parent_Job_ID = "" then "" else String (Digest)),
         V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Audience;

   function Publish_User_Message
     (Base    : String;
      UID     : String;
      Message : Dasyure_JSON.Value) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Dasyure_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.User_Scope, UID,
         Dasyure_Spool_Envelope_Helpers.Message_Job, UID, Data, "",
         V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_User_Message;

   function Publish_Pending_Status_Update
     (Base    : String;
      UID     : String;
      Message : Dasyure_JSON.Value) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Prepared : Dasyure_JSON.Value := Message;
      Status : V2_Publication_Status;
   begin
      if Dasyure_JSON.Kind (Prepared) /= Dasyure_JSON.Object_Value then
         return False;
      end if;

      Dasyure_JSON.Set_Field (Prepared, Dasyure_Local_Delivery_Emission_Helpers
           .Pending_Status_Update_Field,
         Dasyure_Local_Delivery_Emission_Helpers
           .Pending_Status_Update_Value);
      Dasyure_JSON.Set_Field (Data, "message", Prepared);

      declare
         Digest : constant GNAT.SHA256.Message_Digest :=
           GNAT.SHA256.Digest
             ("pending-status-update" & ASCII.NUL & UID & ASCII.NUL
              & Write (Prepared));
         Stable_ID : constant String := String (Digest);
      begin
         V2_Runtime.Publish
           (Base, Dasyure_Spool_Envelope_Helpers.User_Scope, UID,
            Dasyure_Spool_Envelope_Helpers.Message_Job, UID, Data,
            Stable_ID, V2_Due_After (0), Status);
      end;
      return Published_OK (Status);
   exception
      when others =>
         return False;
   end Publish_Pending_Status_Update;

   function Publish_Message_Child
     (Base          : String;
      UID           : String;
      Parent_Job_ID : String;
      Message       : Dasyure_JSON.Value) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("message-child" & ASCII.NUL & Parent_Job_ID & ASCII.NUL & UID);
      Stable_ID : constant String := String (Digest);
   begin
      Dasyure_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.User_Scope, UID,
         Dasyure_Spool_Envelope_Helpers.Message_Job, UID, Data, Stable_ID,
         V2_Due_After (0), Status);
      return Published_OK (Status);
   exception
      when others =>
         return False;
   end Publish_Message_Child;

   function Unix_Microseconds
     (Date : Ada.Calendar.Time)
      return Dasyure_Spool_Helpers.V2_Timestamp
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (1970, 1, 1, 0.0, Time_Zone => 0);
      Elapsed : constant Duration := Date - Epoch;
      Whole_Seconds : Long_Long_Integer;
      Fraction : Duration;
      Fraction_Us : Long_Long_Integer;
   begin
      if Elapsed <= 0.0 then
         return 0;
      end if;
      Whole_Seconds := Long_Long_Integer (Elapsed);
      if Duration (Whole_Seconds) > Elapsed then
         Whole_Seconds := Whole_Seconds - 1;
      end if;
      Fraction := Elapsed - Duration (Whole_Seconds);
      Fraction_Us := Long_Long_Integer (Fraction * 1_000_000.0);
      if Duration (Fraction_Us) / 1_000_000.0 > Fraction then
         Fraction_Us := Fraction_Us - 1;
      end if;
      if Whole_Seconds >
        Long_Long_Integer (Dasyure_Spool_Helpers.V2_Timestamp'Last)
          / 1_000_000
      then
         return Dasyure_Spool_Helpers.V2_Timestamp'Last;
      end if;
      return Dasyure_Spool_Helpers.V2_Timestamp
        (Whole_Seconds * 1_000_000 + Fraction_Us);
   exception
      when others =>
         return 0;
   end Unix_Microseconds;

   function Publish_Scheduled
     (Base        : String;
      UID         : String;
      Object_ID   : String;
      Published   : String) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest ("scheduled" & ASCII.NUL & UID & ASCII.NUL & Object_ID);
      Stable_ID : constant String := String (Digest);
      Date : Ada.Calendar.Time;
      Due_Us : Dasyure_Spool_Helpers.V2_Timestamp;
   begin
      if Published'Length < 19 then
         return False;
      end if;
      Date := Ada.Calendar.Formatting.Time_Of
        (Ada.Calendar.Year_Number'Value
           (Published (Published'First .. Published'First + 3)),
         Ada.Calendar.Month_Number'Value
           (Published (Published'First + 5 .. Published'First + 6)),
         Ada.Calendar.Day_Number'Value
           (Published (Published'First + 8 .. Published'First + 9)),
         Ada.Calendar.Day_Duration
           (Ada.Calendar.Formatting.Hour_Number'Value
              (Published (Published'First + 11 .. Published'First + 12)))
           * 3_600.0
           + Ada.Calendar.Day_Duration
             (Ada.Calendar.Formatting.Minute_Number'Value
                (Published (Published'First + 14 .. Published'First + 15)))
             * 60.0
           + Ada.Calendar.Day_Duration
             (Ada.Calendar.Formatting.Second_Number'Value
                (Published (Published'First + 17 .. Published'First + 18))),
         Time_Zone => 0);
      Due_Us := Unix_Microseconds (Date);
      Dasyure_JSON.Set_Field (Data, "message", Object_ID);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.User_Scope, UID,
         Dasyure_Spool_Envelope_Helpers.Scheduled_Job, UID, Data,
         Stable_ID, Due_Us, Status);
      return Published_OK (Status);
   exception
      when others =>
         return False;
   end Publish_Scheduled;

   function Publish_Account_Import
     (Base      : String;
      UID       : String;
      Operation : String;
      Account   : String;
      Batch     : String) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("account-import" & ASCII.NUL & UID & ASCII.NUL & Batch
           & ASCII.NUL & Operation & ASCII.NUL & Account);
   begin
      Dasyure_JSON.Set_Field (Data, "operation", Operation);
      Dasyure_JSON.Set_Field (Data, "account", Account);
      Dasyure_JSON.Set_Field (Data, "batch", Batch);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.User_Scope, UID,
         Dasyure_Spool_Envelope_Helpers.Account_Import_Job, UID, Data,
         String (Digest), V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Account_Import;

   function Retention_Locality_Name
     (Locality : Retention_Locality) return String
   is
   begin
      case Locality is
         when Retain_All    => return "all";
         when Retain_Local  => return "local";
         when Retain_Remote => return "remote";
      end case;
   end Retention_Locality_Name;

   function Timeline_To_V2
     (Timeline : Dasyure_Local_Delivery_Helpers.Timeline_Kind)
      return Dasyure_Spool_Helpers.V2_Local_Timeline
   is
   begin
      case Timeline is
         when Dasyure_Local_Delivery_Helpers.Federated_Timeline =>
            return Dasyure_Spool_Helpers.V2_Local_Federated;
         when Dasyure_Local_Delivery_Helpers.Home_Timeline =>
            return Dasyure_Spool_Helpers.V2_Local_Home;
         when Dasyure_Local_Delivery_Helpers.Notifications_Timeline =>
            return Dasyure_Spool_Helpers.V2_Local_Notifications;
         when Dasyure_Local_Delivery_Helpers.Groups_Timeline =>
            return Dasyure_Spool_Helpers.V2_Local_Groups;
         when Dasyure_Local_Delivery_Helpers.Authored_Timeline =>
            return Dasyure_Spool_Helpers.V2_Local_Authored;
      end case;
   end Timeline_To_V2;

   function Publish_Local_Action
     (Base       : String;
      Queue_UID  : String;
      Timeline   : Dasyure_Local_Delivery_Helpers.Timeline_Kind;
      Data       : Dasyure_JSON.Value;
      Logical_ID : String) return Boolean
   is
      Status : V2_Publication_Status :=
        Dasyure_Durable_Spool.V2.IO_Failure;
      Attempt : Natural := 0;
   begin
      loop
         V2_Runtime.Publish_Local
           (Base       => Base,
            Queue_UID  => Queue_UID,
            Timeline   => Timeline_To_V2 (Timeline),
            Data       => Data,
            Logical_ID => Logical_ID,
            Due_Us     => V2_Due_After (0),
            Status     => Status,
            Kind       => Dasyure_Spool_Envelope_Helpers.Local_Action_Job);
         exit when Status /= Dasyure_Durable_Spool.V2.Try_Again;
         Attempt := Attempt + 1;
         exit when Attempt >= 5;
         delay 0.02;
      end loop;
      return Published_OK (Status);
   exception
      when others =>
         return False;
   end Publish_Local_Action;

   function Publish_Clear_Notifications
     (Base : String;
      UID  : String) return Boolean
   is
      use Dasyure_Local_Delivery_Helpers;
      Data : Dasyure_JSON.Value := Create_Object;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("local_action" & ASCII.NUL & "clear_notifications" & ASCII.NUL
           & UID);
   begin
      if not Valid_Owner (Notifications_Timeline, UID) then
         return False;
      end if;
      Dasyure_JSON.Set_Field (Data, "action", "clear_notifications");
      Dasyure_JSON.Set_Field (Data, "timeline", "notifications");
      return Publish_Local_Action
        (Base, UID, Notifications_Timeline, Data, String (Digest));
   end Publish_Clear_Notifications;

   function Publish_Local_Retention
     (Base     : String;
      UID      : String;
      Timeline : Dasyure_Local_Delivery_Helpers.Timeline_Kind;
      Days     : Positive;
      Locality : Retention_Locality) return Boolean
   is
      use Dasyure_Local_Delivery_Helpers;
      use type Dasyure_Local_Delivery_Helpers.Timeline_Kind;
      Federated : constant Boolean := Timeline = Federated_Timeline;
      Owner : constant String := (if Federated then "" else UID);
      Days_Text : constant String :=
        Ada.Strings.Fixed.Trim (Positive'Image (Days), Ada.Strings.Left);
      Locality_Text : constant String := Retention_Locality_Name (Locality);
      Data : Dasyure_JSON.Value := Create_Object;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("local_action" & ASCII.NUL & "retention" & ASCII.NUL & Owner
           & ASCII.NUL & Timeline_Name (Timeline) & ASCII.NUL & Days_Text
           & ASCII.NUL & Locality_Text);
   begin
      if not Valid_Owner (Timeline, Owner) then
         return False;
      end if;
      Dasyure_JSON.Set_Field (Data, "action", "retention");
      Dasyure_JSON.Set_Field (Data, "timeline", Timeline_Name (Timeline));
      Dasyure_JSON.Set_Field (Data, "days", Days_Text);
      Dasyure_JSON.Set_Field (Data, "locality", Locality_Text);
      return Publish_Local_Action
        (Base, Owner, Timeline, Data, String (Digest));
   end Publish_Local_Retention;

   function Publish_Local_Delivery
     (Base            : String;
      UID             : String;
      Parent_Job_ID   : String;
      Timeline        : Dasyure_Local_Delivery_Helpers.Timeline_Kind;
      Operation       : Dasyure_Local_Delivery_Helpers.Mutation_Operation;
      Entry_Key       : String;
      Mutation_Key    : String;
      Entry_ID        : String;
      Object_ID       : String;
      Revision        : String;
      Projection_Type : Dasyure_Local_Delivery_Helpers.Projection_Kind;
      Projection      : Dasyure_JSON.Value;
      Counter_Kind    : Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind :=
        Dasyure_Local_Delivery_Helpers.No_Counter;
      Counter_Value   : String := "";
      Resolution      : Dasyure_Local_Delivery_Helpers.Resolution_Mode :=
        Dasyure_Local_Delivery_Helpers.Explicit_Resolution) return Boolean
   is
      use type Dasyure_Local_Delivery_Helpers.Timeline_Kind;
      use type Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind;
      use type Dasyure_Local_Delivery_Helpers.Resolution_Mode;
      Item : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Scope : constant Dasyure_Spool_Envelope_Helpers.Queue_Scope :=
        (if Timeline = Dasyure_Local_Delivery_Helpers.Federated_Timeline
         then Dasyure_Spool_Envelope_Helpers.Global_Scope
         else Dasyure_Spool_Envelope_Helpers.User_Scope);
      Queue_UID : constant String :=
        (if Scope = Dasyure_Spool_Envelope_Helpers.Global_Scope
         then "" else UID);
      Projection_Text : constant String := Write (Projection);
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("local_delivery" & ASCII.NUL & Parent_Job_ID & ASCII.NUL
           & UID & ASCII.NUL
           & Dasyure_Local_Delivery_Helpers.Timeline_Name (Timeline)
           & ASCII.NUL
           & Dasyure_Local_Delivery_Helpers.Operation_Name (Operation)
           & ASCII.NUL & Entry_ID & ASCII.NUL & Mutation_Key
           & (if Counter_Kind = Dasyure_Local_Delivery_Helpers.No_Counter
              then ""
              else ASCII.NUL
                & Dasyure_Local_Delivery_Helpers.Counter_Name (Counter_Kind)
                & ASCII.NUL & Counter_Value));
      Stable_ID : constant String :=
        String (Digest);

      function V2_Timeline
        return Dasyure_Spool_Helpers.V2_Local_Timeline
      is
      begin
         case Timeline is
            when Dasyure_Local_Delivery_Helpers.Federated_Timeline =>
               return Dasyure_Spool_Helpers.V2_Local_Federated;
            when Dasyure_Local_Delivery_Helpers.Home_Timeline =>
               return Dasyure_Spool_Helpers.V2_Local_Home;
            when Dasyure_Local_Delivery_Helpers.Notifications_Timeline =>
               return Dasyure_Spool_Helpers.V2_Local_Notifications;
            when Dasyure_Local_Delivery_Helpers.Groups_Timeline =>
               return Dasyure_Spool_Helpers.V2_Local_Groups;
            when Dasyure_Local_Delivery_Helpers.Authored_Timeline =>
               return Dasyure_Spool_Helpers.V2_Local_Authored;
         end case;
      end V2_Timeline;

      procedure Log_Rejected (Reason : String) is
      begin
         Dasyure_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "rejected",
            Reason  => Reason,
            File    => "src/storage/dasyure_queue_publisher.adb",
            Line    => 1,
            Site    => "xulf-86ec98be-60b1-4e5a-bf65-dbf4ed52778d",
            Extra   =>
              Dasyure_Log.Field
                ("timeline",
                 Dasyure_Local_Delivery_Helpers.Timeline_Name (Timeline))
              & Dasyure_Log.Field
                ("owner-present", Boolean'Image (Queue_UID /= ""))
              & Dasyure_Log.Field
                ("parent-present", Boolean'Image (Parent_Job_ID /= ""))
              & Dasyure_Log.Field
                ("entry-key-valid",
                 Boolean'Image
                   (Dasyure_Local_Delivery_Helpers.Valid_Order_Key
                      (Entry_Key)))
              & Dasyure_Log.Field
                ("mutation-key-valid",
                 Boolean'Image
                   (Dasyure_Local_Delivery_Helpers.Valid_Order_Key
                      (Mutation_Key)))
              & Dasyure_Log.Field
                ("entry-id-bytes", Entry_ID'Length)
              & Dasyure_Log.Field
                ("object-id-bytes", Object_ID'Length)
              & Dasyure_Log.Field
                ("revision-valid",
                 Boolean'Image
                   (Dasyure_Local_Delivery_Helpers.Valid_Revision
                      (Revision)))
              & Dasyure_Log.Field
                ("projection-object",
                 Boolean'Image (Dasyure_JSON.Kind (Projection) = Dasyure_JSON.Object_Value))
              & Dasyure_Log.Field
                ("projection-empty",
                 Boolean'Image
                   (Dasyure_JSON.Kind (Projection) = Dasyure_JSON.Object_Value
                    and then Field_Count (Projection) = 0))
              & Dasyure_Log.Field
                ("projection-bytes", Projection_Text'Length)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "timeline,owner-present,parent-present,entry-key-valid,"
              & "mutation-key-valid,entry-id-bytes,object-id-bytes,"
              & "revision-valid,projection-object,projection-empty,"
              & "projection-bytes,retry");
      end Log_Rejected;
   begin
      if Parent_Job_ID = "" then
         Log_Rejected ("missing-parent-job-id");
         return False;
      elsif not Dasyure_Local_Delivery_Helpers.Valid_Owner
        (Timeline, Queue_UID)
      then
         Log_Rejected ("invalid-owner");
         return False;
      elsif not Dasyure_Local_Delivery_Helpers.Mutation_Shape_Valid
          (Operation            => Operation,
           Timeline             => Timeline,
           Projection           => Projection_Type,
           Entry_Key            => Entry_Key,
           Mutation_Key         => Mutation_Key,
           Entry_ID_Length      => Entry_ID'Length,
           Object_ID_Length     => Object_ID'Length,
           Revision             => Revision,
           Projection_Is_Object => Dasyure_JSON.Kind (Projection) = Dasyure_JSON.Object_Value,
           Projection_Is_Empty  =>
             Dasyure_JSON.Kind (Projection) = Dasyure_JSON.Object_Value
             and then Field_Count (Projection) = 0,
           Projection_Bytes     => Projection_Text'Length,
           Counter_Kind         => Counter_Kind,
           Counter_Value_Length => Counter_Value'Length,
           Resolution           => Resolution)
      then
         Log_Rejected ("invalid-mutation-shape");
         return False;
      end if;

      Dasyure_JSON.Set_Field (Item, "operation",
         Dasyure_Local_Delivery_Helpers.Operation_Name (Operation));
      Dasyure_JSON.Set_Field (Item, "timeline",
         Dasyure_Local_Delivery_Helpers.Timeline_Name (Timeline));
      Dasyure_JSON.Set_Field (Item, "entry_key", Entry_Key);
      Dasyure_JSON.Set_Field (Item, "mutation_key", Mutation_Key);
      Dasyure_JSON.Set_Field (Item, "entry_id", Entry_ID);
      Dasyure_JSON.Set_Field (Item, "object_id", Object_ID);
      Dasyure_JSON.Set_Field (Item, "revision", Revision);
      Dasyure_JSON.Set_Field (Item, "projection_kind",
         Dasyure_Local_Delivery_Helpers.Projection_Name (Projection_Type));
      Dasyure_JSON.Set_Field (Item, "projection", Projection);
      if Counter_Kind /= Dasyure_Local_Delivery_Helpers.No_Counter then
         declare
            Counter : Dasyure_JSON.Value := Create_Object;
         begin
            Dasyure_JSON.Set_Field
              (Counter, "kind",
               Dasyure_Local_Delivery_Helpers.Counter_Name (Counter_Kind));
            Dasyure_JSON.Set_Field (Counter, "value", Counter_Value);
            Dasyure_JSON.Set_Field (Item, "counter", Counter);
         end;
      end if;
      if Resolution /= Dasyure_Local_Delivery_Helpers.Explicit_Resolution then
         Dasyure_JSON.Set_Field
           (Item, "resolution",
            Dasyure_Local_Delivery_Helpers.Resolution_Name (Resolution));
      end if;

      V2_Runtime.Publish_Local
        (Base       => Base,
         Queue_UID  => Queue_UID,
         Timeline   => V2_Timeline,
         Data       => Item,
         Logical_ID => Stable_ID,
         Due_Us     => V2_Due_After (0),
         Status     => Status);
      if not Published_OK (Status) then
         Dasyure_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "failed",
            Reason  => "durable-spool-publication-status",
            File    => "src/storage/dasyure_queue_publisher.adb",
            Line    => 1,
            Site    => "xulf-52a7ffaf-5826-430c-9185-d12325e1c46f",
            Extra   =>
              Dasyure_Log.Field
                ("timeline",
                 Dasyure_Local_Delivery_Helpers.Timeline_Name (Timeline))
              & Dasyure_Log.Field
                ("status",
                 Dasyure_Durable_Spool.V2.Publication_Status'Image
                   (Status))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "timeline,status,retry");
      end if;
      Dasyure_Log.Debug_XULF
        (Context => "local-delivery.publisher",
         Event   => "child-publish-result",
         Reason  => "durable-spool-import-status",
         File    => "src/storage/dasyure_queue_publisher.adb",
         Line    => 1,
         Site    => "xulf-f0a67f2b-917c-4492-b8fc-659203a81110",
         Extra   =>
           Dasyure_Log.Field
             ("timeline",
              Dasyure_Local_Delivery_Helpers.Timeline_Name (Timeline))
           & Dasyure_Log.Field ("uid", (if UID = "" then "n/a" else UID))
           & Dasyure_Log.Field ("parent-job-id", Parent_Job_ID)
           & Dasyure_Log.Field ("child-job-id", Stable_ID)
           & Dasyure_Log.Field ("entry-id", Entry_ID)
           & Dasyure_Log.Field
             ("operation",
              Dasyure_Local_Delivery_Helpers.Operation_Name (Operation))
           & Dasyure_Log.Field
             ("status",
              Dasyure_Durable_Spool.V2.Publication_Status'Image (Status))
           & Dasyure_Log.Field
             ("retry",
              (if Status in Dasyure_Durable_Spool.V2.Published
                 | Dasyure_Durable_Spool.V2.Already_Present
               then "false" else "true")),
         Required_Fields =>
           "timeline,uid,parent-job-id,child-job-id,entry-id,operation,status,retry");
      return Published_OK (Status);
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "failed",
            Reason  => "publisher-exception",
            File    => "src/storage/dasyure_queue_publisher.adb",
            Line    => 1,
            Site    => "xulf-ce16d25f-a570-4071-be33-d4ad1ccb5bd7",
            Extra   =>
              Dasyure_Log.Field
                ("timeline",
                 Dasyure_Local_Delivery_Helpers.Timeline_Name (Timeline))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "timeline,exception,retry");
         return False;
   end Publish_Local_Delivery;

   function Publish_User_Request
     (Base            : String;
      UID             : String;
      Kind            : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      Value           : String;
      Forward_Seconds : Natural := 0) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Dasyure_JSON.Set_Field (Data, (if Kind = Dasyure_Spool_Envelope_Helpers.Actor_Refresh_Job
          then "actor" else "message"),
         Value);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.User_Scope, UID, Kind, UID,
         Data, "", V2_Due_After (Forward_Seconds), Status);
      if not Published_OK (Status) then
         --  The same request being written at this moment is a race:
         --  the next one asks again.  Anything else is a failure.
         if Status = Dasyure_Durable_Spool.V2.Try_Again then
            Dasyure_Log.Debug_XULF
              (Context => "queue.publisher",
               Event   => "user-request-not-published",
               Reason  => "try-again",
               File    => "src/storage/dasyure_queue_publisher.adb",
               Line    => 1,
               Site    => "xulf-d51b2336-7482-4b75-b674-337b78caf38d",
               Extra   =>
                 Dasyure_Log.Field ("uid", UID)
                 & Dasyure_Log.Field
                   ("kind", Dasyure_Spool_Envelope_Helpers.Job_Kind'Image (Kind))
                 & Dasyure_Log.Field ("value", Value),
               Required_Fields => "uid,kind,value");
         else
            Dasyure_Log.Error_XULF
              (Context => "queue.publisher",
               Event   => "user-request-not-published",
               Reason  => V2_Publication_Status'Image (Status),
               File    => "src/storage/dasyure_queue_publisher.adb",
               Line    => 2,
               Extra   =>
                 Dasyure_Log.Field ("uid", UID)
                 & Dasyure_Log.Field
                   ("kind", Dasyure_Spool_Envelope_Helpers.Job_Kind'Image (Kind))
                 & Dasyure_Log.Field ("value", Value)
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields => "uid,kind,value,retry");
         end if;
      end if;
      return Published_OK (Status);
   end Publish_User_Request;

   function Publish_Global_Object
     (Base      : String;
      Kind      : Dasyure_Spool_Envelope_Helpers.Job_Kind;
      Message   : Dasyure_JSON.Value;
      Logical_ID : String := "") return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Dasyure_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.Global_Scope, "", Kind, "",
         Data, Logical_ID, V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Global_Object;

   function Publish_Global_Empty
     (Base : String;
      Kind : Dasyure_Spool_Envelope_Helpers.Job_Kind) return Boolean
   is
      Data : constant Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.Global_Scope, "", Kind, "",
         Data, "", V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Global_Empty;

   function Publish_Actor_Refresh
     (Base            : String;
      UID             : String;
      Actor           : String;
     Forward_Seconds : Natural := 0) return Boolean is
     (Publish_User_Request
        (Base, UID, Dasyure_Spool_Envelope_Helpers.Actor_Refresh_Job,
         Actor, Forward_Seconds));

   function Publish_Object_Request
     (Base            : String;
      UID             : String;
      Object_ID       : String;
      Forward_Seconds : Natural := 0;
      Deliver_Home    : Boolean := False) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Dasyure_JSON.Set_Field (Data, "message", Object_ID);
      if Deliver_Home then
         Dasyure_JSON.Set_Field (Data, "deliver_home", True);
      end if;
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.User_Scope, UID,
         Dasyure_Spool_Envelope_Helpers.Object_Request_Job, UID,
         Data, "", V2_Due_After (Forward_Seconds), Status);
      return Published_OK (Status);
   end Publish_Object_Request;

   function Publish_Verify_Links
     (Base : String;
      UID  : String) return Boolean is
     (Publish_User_Request
        (Base, UID, Dasyure_Spool_Envelope_Helpers.Verify_Links_Job, ""));

   function Publish_Collect_Outbox
     (Base  : String;
      UID   : String;
      Actor : String) return Boolean is
     (Publish_User_Request
        (Base, UID, Dasyure_Spool_Envelope_Helpers.Collect_Outbox_Job,
         Actor));

   function Publish_Collect_Replies
     (Base      : String;
      UID       : String;
      Object_ID : String) return Boolean is
     (Publish_User_Request
        (Base, UID, Dasyure_Spool_Envelope_Helpers.Collect_Replies_Job,
         Object_ID));

   function Publish_Close_Question
     (Base            : String;
      UID             : String;
      Object_ID       : String;
     Forward_Seconds : Natural := 0) return Boolean is
     (Publish_User_Request
        (Base, UID, Dasyure_Spool_Envelope_Helpers.Close_Question_Job,
         Object_ID, Forward_Seconds));

   function Publish_Webmention
     (Base    : String;
      Message : Dasyure_JSON.Value) return Boolean
   is
      Projection : Dasyure_JSON.Value := Create_Object;
   begin
      if Dasyure_JSON.Kind (Message) /= Dasyure_JSON.Object_Value
        or else not Dasyure_JSON.Has_Field (Message, "id")
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Message, "id"))
          /= Dasyure_JSON.String_Value
        or else not Dasyure_JSON.Has_Field (Message, "content")
        or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Message, "content"))
          /= Dasyure_JSON.String_Value
      then
         return False;
      end if;
      --  The worker consumes only these two fields. Persist the bounded
      --  job shape, not an entire status with attachments and actor metadata.
      Dasyure_JSON.Set_Field (Projection, "id", Dasyure_JSON.Value'(Dasyure_JSON.Field (
        Message,
        "id")));
      Dasyure_JSON.Set_Field (Projection, "content", Dasyure_JSON.Value'(Dasyure_JSON.Field (
        Message,
        "content")));
      return Publish_Global_Object
        (Base, Dasyure_Spool_Envelope_Helpers.Webmention_Job, Projection);
   end Publish_Webmention;

   function Publish_RSS_Hashtag_Poll (Base : String) return Boolean is
   begin
      return Publish_Global_Empty
        (Base, Dasyure_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job);
   end Publish_RSS_Hashtag_Poll;

   function Publish_Purge (Base : String) return Boolean is
   begin
      return Publish_Global_Empty
        (Base, Dasyure_Spool_Envelope_Helpers.Purge_Job);
   end Publish_Purge;

   function Publish_Fsck (Base : String) return Boolean is
   begin
      return Publish_Global_Empty
        (Base, Dasyure_Spool_Envelope_Helpers.Fsck_Job);
   end Publish_Fsck;

   function Publish_Instance_Policy_Probe
     (Base        : String;
      Remote_Host : String) return Boolean
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Message : Dasyure_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Normalized_Host : constant String :=
        (if Remote_Host'Length <= Dasyure_URL_Helpers.Max_URL_Length
         then Dasyure_URL_Helpers.Normalize_Host (Remote_Host)
         else "");
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("instance-probe" & ASCII.NUL & Normalized_Host);
      Stable_ID : constant String := String (Digest);
   begin
      if Normalized_Host = "" then
         return False;
      end if;

      Dasyure_JSON.Set_Field (Message, "host", Normalized_Host);
      Dasyure_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Dasyure_Spool_Envelope_Helpers.Global_Scope, "",
         Dasyure_Spool_Envelope_Helpers.Instance_Policy_Probe_Job, "",
         Data, Stable_ID, V2_Due_After (0), Status);
      return Published_OK (Status);
   exception
      when others =>
         return False;
   end Publish_Instance_Policy_Probe;
end Dasyure_Queue_Publisher;
