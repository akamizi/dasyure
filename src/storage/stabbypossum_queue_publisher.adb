with Ada.Strings.Unbounded;
with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Exceptions;

with GNAT.SHA256;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Local_Delivery_Emission_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_URL_Helpers;

package body Stabbypossum_Queue_Publisher is
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;
   use type Ada.Calendar.Time;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Durable_Spool.V2.Open_Status;
   use type Stabbypossum_Durable_Spool.V2.Publication_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;


   subtype V2_Publication_Status is
     Stabbypossum_Durable_Spool.V2.Publication_Status;

   function Stable_Logical_ID
     (Channel  : String;
      UID      : String;
      Event_ID : String) return String
   is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          (Channel & ASCII.NUL & UID & ASCII.NUL & Event_ID);
   begin
      return (if Event_ID = "" then "" else String (Digest));
   end Stable_Logical_ID;

   --  Every publication opens its queue from the disk.  The handles used
   --  to be kept, one per partition, in a protected object that every
   --  publisher of the process went through in turn: a copy of what the
   --  disk says, and a lock the operating system already provides.
   package V2_Runtime is
      procedure Publish
        (Base          : String;
         Scope         : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
         Queue_UID     : String;
         Kind          : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
         Principal_UID : String;
         Data          : Stabbypossum_JSON.Value;
         Logical_ID    : String;
         Due_Us        : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Status        : out V2_Publication_Status;
         Source        : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source :=
           Stabbypossum_Spool_Envelope_Helpers.Internal_Source;
         Verified_Key_ID : String := "");
      procedure Publish_Raw
        (Base            : String;
         Scope           : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
         Queue_UID       : String;
         Raw_Body        : String;
         Request         : Stabbypossum_JSON.Value;
         Verified_Key_ID : String;
         Logical_ID      : String;
         Due_Us          : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Status          : out V2_Publication_Status);
      procedure Publish_Local
        (Base          : String;
         Queue_UID     : String;
         Timeline      : Stabbypossum_Spool_Helpers.V2_Local_Timeline;
         Data          : Stabbypossum_JSON.Value;
         Logical_ID    : String;
         Due_Us        : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Status        : out V2_Publication_Status);
   end V2_Runtime;

   package body V2_Runtime is
      function Open_Failure
        (Open_Result : Stabbypossum_Durable_Spool.V2.Open_Status)
         return V2_Publication_Status is
        (if Open_Result = Stabbypossum_Durable_Spool.V2.Queue_Ambiguous
         then Stabbypossum_Durable_Spool.V2.Ambiguous_IO
         else Stabbypossum_Durable_Spool.V2.IO_Failure);

      procedure Publish
        (Base          : String;
         Scope         : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
         Queue_UID     : String;
         Kind          : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
         Principal_UID : String;
         Data          : Stabbypossum_JSON.Value;
         Logical_ID    : String;
         Due_Us        : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Status        : out V2_Publication_Status;
         Source        : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source :=
           Stabbypossum_Spool_Envelope_Helpers.Internal_Source;
         Verified_Key_ID : String := "")
      is
         Queue : Stabbypossum_Durable_Spool.V2.Queue_Handle;
         Open_Result : Stabbypossum_Durable_Spool.V2.Open_Status;
         Ignored_ID : Unbounded_String;
      begin
         Stabbypossum_Durable_Spool.V2.Open_Queue
           (Base       => Base,
            Scope      => Scope,
            UID        => Queue_UID,
            Generation => Stabbypossum_Spool_V2_Runtime.Generation,
            Now_Us     => Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
            Queue      => Queue,
            Status     => Open_Result);
         if Open_Result /= Stabbypossum_Durable_Spool.V2.Queue_Ready then
            Status := Open_Failure (Open_Result);
            return;
         end if;
         Stabbypossum_Durable_Spool.V2.Publish_Canonical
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
            Status := Stabbypossum_Durable_Spool.V2.IO_Failure;
      end Publish;

      procedure Publish_Local
        (Base          : String;
         Queue_UID     : String;
         Timeline      : Stabbypossum_Spool_Helpers.V2_Local_Timeline;
         Data          : Stabbypossum_JSON.Value;
         Logical_ID    : String;
         Due_Us        : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Status        : out V2_Publication_Status)
      is
         Queue : Stabbypossum_Durable_Spool.V2.Queue_Handle;
         Open_Result : Stabbypossum_Durable_Spool.V2.Open_Status;
         Ignored_ID : Unbounded_String;
      begin
         Stabbypossum_Durable_Spool.V2.Open_Local_Queue
           (Base       => Base,
            UID        => Queue_UID,
            Timeline   => Timeline,
            Generation => Stabbypossum_Spool_V2_Runtime.Generation,
            Now_Us     => Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
            Queue      => Queue,
            Status     => Open_Result);
         if Open_Result /= Stabbypossum_Durable_Spool.V2.Queue_Ready then
            Status := Open_Failure (Open_Result);
            return;
         end if;
         Stabbypossum_Durable_Spool.V2.Publish_Canonical
           (Queue         => Queue,
            Kind          =>
              Stabbypossum_Spool_Envelope_Helpers.Local_Delivery_Job,
            Principal_UID => Queue_UID,
            Data          => Data,
            Logical_ID    => Logical_ID,
            Due_Us        => Due_Us,
            Source        => Stabbypossum_Spool_Envelope_Helpers.Internal_Source,
            Queue_ID      => Ignored_ID,
            Status        => Status);
      exception
         when others =>
            Status := Stabbypossum_Durable_Spool.V2.IO_Failure;
      end Publish_Local;

      procedure Publish_Raw
        (Base            : String;
         Scope           : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
         Queue_UID       : String;
         Raw_Body        : String;
         Request         : Stabbypossum_JSON.Value;
         Verified_Key_ID : String;
         Logical_ID      : String;
         Due_Us          : Stabbypossum_Spool_Helpers.V2_Timestamp;
         Status          : out V2_Publication_Status)
      is
         Queue : Stabbypossum_Durable_Spool.V2.Queue_Handle;
         Open_Result : Stabbypossum_Durable_Spool.V2.Open_Status;
         Ignored_ID : Unbounded_String;
      begin
         Stabbypossum_Durable_Spool.V2.Open_Queue
           (Base       => Base,
            Scope      => Scope,
            UID        => Queue_UID,
            Generation => Stabbypossum_Spool_V2_Runtime.Generation,
            Now_Us     => Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
            Queue      => Queue,
            Status     => Open_Result);
         if Open_Result /= Stabbypossum_Durable_Spool.V2.Queue_Ready then
            Status := Open_Failure (Open_Result);
            return;
         end if;
         Stabbypossum_Durable_Spool.V2.Publish_Verified_Input_Raw
           (Queue           => Queue,
            Raw_Body        => Raw_Body,
            Safe_Request    => Request,
            Content_Type    => String'(Stabbypossum_JSON.Get (Request, "content-type")),
            Verified_Key_ID => Verified_Key_ID,
            Logical_ID      => Logical_ID,
            Due_Us          => Due_Us,
            Queue_ID        => Ignored_ID,
            Status          => Status);
      exception
         when others =>
            Status := Stabbypossum_Durable_Spool.V2.IO_Failure;
      end Publish_Raw;
   end V2_Runtime;

   function V2_Due_After
     (Forward_Seconds : Natural)
      return Stabbypossum_Spool_Helpers.V2_Timestamp
   is
      Now : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
        Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds;
      Seconds : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
        Stabbypossum_Spool_Helpers.V2_Timestamp (Forward_Seconds);
   begin
      if Seconds > Stabbypossum_Spool_Helpers.V2_Timestamp'Last / 1_000_000
        or else Seconds * 1_000_000 >
          Stabbypossum_Spool_Helpers.V2_Timestamp'Last - Now
      then
         return Stabbypossum_Spool_Helpers.V2_Timestamp'Last;
      end if;
      return Now + Seconds * 1_000_000;
   end V2_Due_After;

   function Published_OK (Status : V2_Publication_Status) return Boolean is
     (Status in Stabbypossum_Durable_Spool.V2.Published
        | Stabbypossum_Durable_Spool.V2.Already_Present);

   procedure Publish_Verified_Input
     (Base            : String;
      UID             : String;
      Raw_Body        : String;
      Request         : Stabbypossum_JSON.Value;
      Verified_Key_ID : String;
      Activity_ID     : String;
      Status          : out Verified_Input_Status;
      Hold_Seconds    : Natural := 0)
   is
      Scope : constant Stabbypossum_Spool_Envelope_Helpers.Queue_Scope :=
        (if UID = "" then Stabbypossum_Spool_Envelope_Helpers.Global_Scope
         else Stabbypossum_Spool_Envelope_Helpers.User_Scope);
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
         when Stabbypossum_Durable_Spool.V2.Published =>
            Status := Input_Published;
         when Stabbypossum_Durable_Spool.V2.Already_Present =>
            Status := Input_Already_Present;
         when Stabbypossum_Durable_Spool.V2.Previously_Quarantined =>
            Status := Input_Previously_Quarantined;
         when Stabbypossum_Durable_Spool.V2.Invalid_Input =>
            Status := Input_Invalid;
         when Stabbypossum_Durable_Spool.V2.Too_Large =>
            Status := Input_Too_Large;
         when Stabbypossum_Durable_Spool.V2.Admission_Source_Full =>
            Status := Input_Source_Full;
         when Stabbypossum_Durable_Spool.V2.Admission_Global_Full =>
            Status := Input_Global_Full;
         when Stabbypossum_Durable_Spool.V2.IO_Failure =>
            Status := Input_IO_Failure;
         when Stabbypossum_Durable_Spool.V2.Ambiguous_IO =>
            Status := Input_Ambiguous_IO;
         when Stabbypossum_Durable_Spool.V2.Try_Again =>
            Status := Input_Try_Again;
         when Stabbypossum_Durable_Spool.V2.Spool_Starting =>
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
      Message         : Stabbypossum_JSON.Value;
      Request         : Stabbypossum_JSON.Value;
      Verified_Key_ID : String) return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("input-child" & ASCII.NUL & Parent_Job_ID & ASCII.NUL & UID);
      Stable_ID : constant String := String (Digest);
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      Stabbypossum_JSON.Set_Field (Data, "req", Request);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID,
         Stabbypossum_Spool_Envelope_Helpers.Input_Job, UID, Data, Stable_ID,
         V2_Due_After (0), Status,
         Stabbypossum_Spool_Envelope_Helpers.ActivityPub_Derived_Source,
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
      Message      : Stabbypossum_JSON.Value;
      Inbox        : String;
      P_Status     : Integer := 0;
      No_Retry     : Boolean := False;
      Target_Actor : String := "") return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      Stabbypossum_JSON.Set_Field (Data, "p_status", P_Status);
      Stabbypossum_JSON.Set_Field (Data, "no_retry", No_Retry);
      Stabbypossum_JSON.Set_Field (Data, "inbox", Inbox);
      Stabbypossum_JSON.Set_Field (Data, "target_actor", Target_Actor);
      Stabbypossum_JSON.Set_Field (Data, "keyid", Signer_Actor);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
         Stabbypossum_Spool_Envelope_Helpers.Output_Job, UID, Data, "",
         V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Output;

   function Publish_User_Message
     (Base    : String;
      UID     : String;
      Message : Stabbypossum_JSON.Value) return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID,
         Stabbypossum_Spool_Envelope_Helpers.Message_Job, UID, Data, "",
         V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_User_Message;

   function Publish_Pending_Status_Update
     (Base    : String;
      UID     : String;
      Message : Stabbypossum_JSON.Value) return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Prepared : Stabbypossum_JSON.Value := Message;
      Status : V2_Publication_Status;
   begin
      if Stabbypossum_JSON.Kind (Prepared) /= Stabbypossum_JSON.Object_Value then
         return False;
      end if;

      Stabbypossum_JSON.Set_Field (Prepared, Stabbypossum_Local_Delivery_Emission_Helpers
           .Pending_Status_Update_Field,
         Stabbypossum_Local_Delivery_Emission_Helpers
           .Pending_Status_Update_Value);
      Stabbypossum_JSON.Set_Field (Data, "message", Prepared);

      declare
         Digest : constant GNAT.SHA256.Message_Digest :=
           GNAT.SHA256.Digest
             ("pending-status-update" & ASCII.NUL & UID & ASCII.NUL
              & Write (Prepared));
         Stable_ID : constant String := String (Digest);
      begin
         V2_Runtime.Publish
           (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID,
            Stabbypossum_Spool_Envelope_Helpers.Message_Job, UID, Data,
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
      Message       : Stabbypossum_JSON.Value) return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("message-child" & ASCII.NUL & Parent_Job_ID & ASCII.NUL & UID);
      Stable_ID : constant String := String (Digest);
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID,
         Stabbypossum_Spool_Envelope_Helpers.Message_Job, UID, Data, Stable_ID,
         V2_Due_After (0), Status);
      return Published_OK (Status);
   exception
      when others =>
         return False;
   end Publish_Message_Child;

   function Unix_Microseconds
     (Date : Ada.Calendar.Time)
      return Stabbypossum_Spool_Helpers.V2_Timestamp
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
        Long_Long_Integer (Stabbypossum_Spool_Helpers.V2_Timestamp'Last)
          / 1_000_000
      then
         return Stabbypossum_Spool_Helpers.V2_Timestamp'Last;
      end if;
      return Stabbypossum_Spool_Helpers.V2_Timestamp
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
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest ("scheduled" & ASCII.NUL & UID & ASCII.NUL & Object_ID);
      Stable_ID : constant String := String (Digest);
      Date : Ada.Calendar.Time;
      Due_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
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
      Stabbypossum_JSON.Set_Field (Data, "message", Object_ID);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID,
         Stabbypossum_Spool_Envelope_Helpers.Scheduled_Job, UID, Data,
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
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("account-import" & ASCII.NUL & UID & ASCII.NUL & Batch
           & ASCII.NUL & Operation & ASCII.NUL & Account);
   begin
      Stabbypossum_JSON.Set_Field (Data, "operation", Operation);
      Stabbypossum_JSON.Set_Field (Data, "account", Account);
      Stabbypossum_JSON.Set_Field (Data, "batch", Batch);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID,
         Stabbypossum_Spool_Envelope_Helpers.Account_Import_Job, UID, Data,
         String (Digest), V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Account_Import;

   function Publish_Local_Delivery
     (Base            : String;
      UID             : String;
      Parent_Job_ID   : String;
      Timeline        : Stabbypossum_Local_Delivery_Helpers.Timeline_Kind;
      Operation       : Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;
      Entry_Key       : String;
      Mutation_Key    : String;
      Entry_ID        : String;
      Object_ID       : String;
      Revision        : String;
      Projection_Type : Stabbypossum_Local_Delivery_Helpers.Projection_Kind;
      Projection      : Stabbypossum_JSON.Value;
      Counter_Kind    : Stabbypossum_Local_Delivery_Helpers.Counter_Delta_Kind :=
        Stabbypossum_Local_Delivery_Helpers.No_Counter;
      Counter_Value   : String := "") return Boolean
   is
      use type Stabbypossum_Local_Delivery_Helpers.Timeline_Kind;
      use type Stabbypossum_Local_Delivery_Helpers.Counter_Delta_Kind;
      Item : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Scope : constant Stabbypossum_Spool_Envelope_Helpers.Queue_Scope :=
        (if Timeline = Stabbypossum_Local_Delivery_Helpers.Federated_Timeline
         then Stabbypossum_Spool_Envelope_Helpers.Global_Scope
         else Stabbypossum_Spool_Envelope_Helpers.User_Scope);
      Queue_UID : constant String :=
        (if Scope = Stabbypossum_Spool_Envelope_Helpers.Global_Scope
         then "" else UID);
      Projection_Text : constant String := Write (Projection);
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("local_delivery" & ASCII.NUL & Parent_Job_ID & ASCII.NUL
           & UID & ASCII.NUL
           & Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Timeline)
           & ASCII.NUL
           & Stabbypossum_Local_Delivery_Helpers.Operation_Name (Operation)
           & ASCII.NUL & Entry_ID & ASCII.NUL & Mutation_Key
           & (if Counter_Kind = Stabbypossum_Local_Delivery_Helpers.No_Counter
              then ""
              else ASCII.NUL
                & Stabbypossum_Local_Delivery_Helpers.Counter_Name (Counter_Kind)
                & ASCII.NUL & Counter_Value));
      Stable_ID : constant String :=
        String (Digest);

      function V2_Timeline
        return Stabbypossum_Spool_Helpers.V2_Local_Timeline
      is
      begin
         case Timeline is
            when Stabbypossum_Local_Delivery_Helpers.Federated_Timeline =>
               return Stabbypossum_Spool_Helpers.V2_Local_Federated;
            when Stabbypossum_Local_Delivery_Helpers.Home_Timeline =>
               return Stabbypossum_Spool_Helpers.V2_Local_Home;
            when Stabbypossum_Local_Delivery_Helpers.Notifications_Timeline =>
               return Stabbypossum_Spool_Helpers.V2_Local_Notifications;
            when Stabbypossum_Local_Delivery_Helpers.Groups_Timeline =>
               return Stabbypossum_Spool_Helpers.V2_Local_Groups;
            when Stabbypossum_Local_Delivery_Helpers.Authored_Timeline =>
               return Stabbypossum_Spool_Helpers.V2_Local_Authored;
         end case;
      end V2_Timeline;

      procedure Log_Rejected (Reason : String) is
      begin
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "rejected",
            Reason  => Reason,
            File    => "src/storage/stabbypossum_queue_publisher.adb",
            Line    => 1,
            Site    => "xulf-86ec98be-60b1-4e5a-bf65-dbf4ed52778d",
            Extra   =>
              Stabbypossum_Log.Field
                ("timeline",
                 Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Timeline))
              & Stabbypossum_Log.Field
                ("owner-present", Boolean'Image (Queue_UID /= ""))
              & Stabbypossum_Log.Field
                ("parent-present", Boolean'Image (Parent_Job_ID /= ""))
              & Stabbypossum_Log.Field
                ("entry-key-valid",
                 Boolean'Image
                   (Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
                      (Entry_Key)))
              & Stabbypossum_Log.Field
                ("mutation-key-valid",
                 Boolean'Image
                   (Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
                      (Mutation_Key)))
              & Stabbypossum_Log.Field
                ("entry-id-bytes", Entry_ID'Length)
              & Stabbypossum_Log.Field
                ("object-id-bytes", Object_ID'Length)
              & Stabbypossum_Log.Field
                ("revision-valid",
                 Boolean'Image
                   (Stabbypossum_Local_Delivery_Helpers.Valid_Revision
                      (Revision)))
              & Stabbypossum_Log.Field
                ("projection-object",
                 Boolean'Image (Stabbypossum_JSON.Kind (Projection) = Stabbypossum_JSON.Object_Value))
              & Stabbypossum_Log.Field
                ("projection-empty",
                 Boolean'Image
                   (Stabbypossum_JSON.Kind (Projection) = Stabbypossum_JSON.Object_Value
                    and then Field_Count (Projection) = 0))
              & Stabbypossum_Log.Field
                ("projection-bytes", Projection_Text'Length)
              & Stabbypossum_Log.Field ("retry", "false"),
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
      elsif not Stabbypossum_Local_Delivery_Helpers.Valid_Owner
        (Timeline, Queue_UID)
      then
         Log_Rejected ("invalid-owner");
         return False;
      elsif not Stabbypossum_Local_Delivery_Helpers.Mutation_Shape_Valid
          (Operation            => Operation,
           Timeline             => Timeline,
           Projection           => Projection_Type,
           Entry_Key            => Entry_Key,
           Mutation_Key         => Mutation_Key,
           Entry_ID_Length      => Entry_ID'Length,
           Object_ID_Length     => Object_ID'Length,
           Revision             => Revision,
           Projection_Is_Object => Stabbypossum_JSON.Kind (Projection) = Stabbypossum_JSON.Object_Value,
           Projection_Is_Empty  =>
             Stabbypossum_JSON.Kind (Projection) = Stabbypossum_JSON.Object_Value
             and then Field_Count (Projection) = 0,
           Projection_Bytes     => Projection_Text'Length,
           Counter_Kind         => Counter_Kind,
           Counter_Value_Length => Counter_Value'Length)
      then
         Log_Rejected ("invalid-mutation-shape");
         return False;
      end if;

      Stabbypossum_JSON.Set_Field (Item, "operation",
         Stabbypossum_Local_Delivery_Helpers.Operation_Name (Operation));
      Stabbypossum_JSON.Set_Field (Item, "timeline",
         Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Timeline));
      Stabbypossum_JSON.Set_Field (Item, "entry_key", Entry_Key);
      Stabbypossum_JSON.Set_Field (Item, "mutation_key", Mutation_Key);
      Stabbypossum_JSON.Set_Field (Item, "entry_id", Entry_ID);
      Stabbypossum_JSON.Set_Field (Item, "object_id", Object_ID);
      Stabbypossum_JSON.Set_Field (Item, "revision", Revision);
      Stabbypossum_JSON.Set_Field (Item, "projection_kind",
         Stabbypossum_Local_Delivery_Helpers.Projection_Name (Projection_Type));
      Stabbypossum_JSON.Set_Field (Item, "projection", Projection);
      if Counter_Kind /= Stabbypossum_Local_Delivery_Helpers.No_Counter then
         declare
            Counter : Stabbypossum_JSON.Value := Create_Object;
         begin
            Stabbypossum_JSON.Set_Field
              (Counter, "kind",
               Stabbypossum_Local_Delivery_Helpers.Counter_Name (Counter_Kind));
            Stabbypossum_JSON.Set_Field (Counter, "value", Counter_Value);
            Stabbypossum_JSON.Set_Field (Item, "counter", Counter);
         end;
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
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "failed",
            Reason  => "durable-spool-publication-status",
            File    => "src/storage/stabbypossum_queue_publisher.adb",
            Line    => 1,
            Site    => "xulf-52a7ffaf-5826-430c-9185-d12325e1c46f",
            Extra   =>
              Stabbypossum_Log.Field
                ("timeline",
                 Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Timeline))
              & Stabbypossum_Log.Field
                ("status",
                 Stabbypossum_Durable_Spool.V2.Publication_Status'Image
                   (Status))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "timeline,status,retry");
      end if;
      Stabbypossum_Log.Debug_XULF
        (Context => "local-delivery.publisher",
         Event   => "child-publish-result",
         Reason  => "durable-spool-import-status",
         File    => "src/storage/stabbypossum_queue_publisher.adb",
         Line    => 1,
         Site    => "xulf-f0a67f2b-917c-4492-b8fc-659203a81110",
         Extra   =>
           Stabbypossum_Log.Field
             ("timeline",
              Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Timeline))
           & Stabbypossum_Log.Field ("uid", (if UID = "" then "n/a" else UID))
           & Stabbypossum_Log.Field ("parent-job-id", Parent_Job_ID)
           & Stabbypossum_Log.Field ("child-job-id", Stable_ID)
           & Stabbypossum_Log.Field ("entry-id", Entry_ID)
           & Stabbypossum_Log.Field
             ("operation",
              Stabbypossum_Local_Delivery_Helpers.Operation_Name (Operation))
           & Stabbypossum_Log.Field
             ("status",
              Stabbypossum_Durable_Spool.V2.Publication_Status'Image (Status))
           & Stabbypossum_Log.Field
             ("retry",
              (if Status in Stabbypossum_Durable_Spool.V2.Published
                 | Stabbypossum_Durable_Spool.V2.Already_Present
               then "false" else "true")),
         Required_Fields =>
           "timeline,uid,parent-job-id,child-job-id,entry-id,operation,status,retry");
      return Published_OK (Status);
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.publisher",
            Event   => "failed",
            Reason  => "publisher-exception",
            File    => "src/storage/stabbypossum_queue_publisher.adb",
            Line    => 1,
            Site    => "xulf-ce16d25f-a570-4071-be33-d4ad1ccb5bd7",
            Extra   =>
              Stabbypossum_Log.Field
                ("timeline",
                 Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Timeline))
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "timeline,exception,retry");
         return False;
   end Publish_Local_Delivery;

   function Publish_User_Request
     (Base            : String;
      UID             : String;
      Kind            : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Value           : String;
      Forward_Seconds : Natural := 0) return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Stabbypossum_JSON.Set_Field (Data, (if Kind = Stabbypossum_Spool_Envelope_Helpers.Actor_Refresh_Job
          then "actor" else "message"),
         Value);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID, Kind, UID,
         Data, "", V2_Due_After (Forward_Seconds), Status);
      if not Published_OK (Status) then
         --  The same request being written at this moment is a race:
         --  the next one asks again.  Anything else is a failure.
         if Status = Stabbypossum_Durable_Spool.V2.Try_Again then
            Stabbypossum_Log.Debug_XULF
              (Context => "queue.publisher",
               Event   => "user-request-not-published",
               Reason  => "try-again",
               File    => "src/storage/stabbypossum_queue_publisher.adb",
               Line    => 1,
               Site    => "xulf-d51b2336-7482-4b75-b674-337b78caf38d",
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field
                   ("kind", Stabbypossum_Spool_Envelope_Helpers.Job_Kind'Image (Kind))
                 & Stabbypossum_Log.Field ("value", Value),
               Required_Fields => "uid,kind,value");
         else
            Stabbypossum_Log.Error_XULF
              (Context => "queue.publisher",
               Event   => "user-request-not-published",
               Reason  => V2_Publication_Status'Image (Status),
               File    => "src/storage/stabbypossum_queue_publisher.adb",
               Line    => 2,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field
                   ("kind", Stabbypossum_Spool_Envelope_Helpers.Job_Kind'Image (Kind))
                 & Stabbypossum_Log.Field ("value", Value)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,kind,value,retry");
         end if;
      end if;
      return Published_OK (Status);
   end Publish_User_Request;

   function Publish_User_Object
     (Base            : String;
      UID             : String;
      Kind            : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Message         : Stabbypossum_JSON.Value;
      Forward_Seconds : Natural := 0;
      Logical_ID      : String := "") return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID, Kind, UID,
         Data, Logical_ID, V2_Due_After (Forward_Seconds), Status);
      return Published_OK (Status);
   end Publish_User_Object;

   function Publish_Global_Object
     (Base      : String;
      Kind      : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Message   : Stabbypossum_JSON.Value;
      Logical_ID : String := "") return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "", Kind, "",
         Data, Logical_ID, V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Global_Object;

   function Publish_Global_Empty
     (Base : String;
      Kind : Stabbypossum_Spool_Envelope_Helpers.Job_Kind) return Boolean
   is
      Data : constant Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "", Kind, "",
         Data, "", V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Global_Empty;

   function Publish_Actor_Refresh
     (Base            : String;
      UID             : String;
      Actor           : String;
     Forward_Seconds : Natural := 0) return Boolean is
     (Publish_User_Request
        (Base, UID, Stabbypossum_Spool_Envelope_Helpers.Actor_Refresh_Job,
         Actor, Forward_Seconds));

   function Publish_Object_Request
     (Base            : String;
      UID             : String;
      Object_ID       : String;
      Forward_Seconds : Natural := 0;
      Deliver_Home    : Boolean := False) return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Object_ID);
      if Deliver_Home then
         Stabbypossum_JSON.Set_Field (Data, "deliver_home", True);
      end if;
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, UID,
         Stabbypossum_Spool_Envelope_Helpers.Object_Request_Job, UID,
         Data, "", V2_Due_After (Forward_Seconds), Status);
      return Published_OK (Status);
   end Publish_Object_Request;

   function Publish_Verify_Links
     (Base : String;
      UID  : String) return Boolean is
     (Publish_User_Request
        (Base, UID, Stabbypossum_Spool_Envelope_Helpers.Verify_Links_Job, ""));

   function Publish_Notify_Webhook
     (Base    : String;
      UID     : String;
      Message : Stabbypossum_JSON.Value;
      Event_ID : String := "") return Boolean is
     (Publish_User_Object
        (Base, UID, Stabbypossum_Spool_Envelope_Helpers.Notify_Webhook_Job,
         Message, Logical_ID =>
           Stable_Logical_ID ("notify-webhook", UID, Event_ID)));

   function Publish_Collect_Outbox
     (Base  : String;
      UID   : String;
      Actor : String) return Boolean is
     (Publish_User_Request
        (Base, UID, Stabbypossum_Spool_Envelope_Helpers.Collect_Outbox_Job,
         Actor));

   function Publish_Collect_Replies
     (Base      : String;
      UID       : String;
      Object_ID : String) return Boolean is
     (Publish_User_Request
        (Base, UID, Stabbypossum_Spool_Envelope_Helpers.Collect_Replies_Job,
         Object_ID));

   function Publish_Close_Question
     (Base            : String;
      UID             : String;
      Object_ID       : String;
     Forward_Seconds : Natural := 0) return Boolean is
     (Publish_User_Request
        (Base, UID, Stabbypossum_Spool_Envelope_Helpers.Close_Question_Job,
         Object_ID, Forward_Seconds));

   function Publish_Webmention
     (Base    : String;
      Message : Stabbypossum_JSON.Value) return Boolean
   is
      Projection : Stabbypossum_JSON.Value := Create_Object;
   begin
      if Stabbypossum_JSON.Kind (Message) /= Stabbypossum_JSON.Object_Value
        or else not Stabbypossum_JSON.Has_Field (Message, "id")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Message, "id"))
          /= Stabbypossum_JSON.String_Value
        or else not Stabbypossum_JSON.Has_Field (Message, "content")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Message, "content"))
          /= Stabbypossum_JSON.String_Value
      then
         return False;
      end if;
      --  The worker consumes only these two fields. Persist the bounded
      --  job shape, not an entire status with attachments and actor metadata.
      Stabbypossum_JSON.Set_Field (Projection, "id", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (
        Message,
        "id")));
      Stabbypossum_JSON.Set_Field (Projection, "content", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (
        Message,
        "content")));
      return Publish_Global_Object
        (Base, Stabbypossum_Spool_Envelope_Helpers.Webmention_Job, Projection);
   end Publish_Webmention;

   function Publish_RSS_Hashtag_Poll (Base : String) return Boolean is
   begin
      return Publish_Global_Empty
        (Base, Stabbypossum_Spool_Envelope_Helpers.RSS_Hashtag_Poll_Job);
   end Publish_RSS_Hashtag_Poll;

   function Publish_Purge (Base : String) return Boolean is
   begin
      return Publish_Global_Empty
        (Base, Stabbypossum_Spool_Envelope_Helpers.Purge_Job);
   end Publish_Purge;

   function Publish_Fsck (Base : String) return Boolean is
   begin
      return Publish_Global_Empty
        (Base, Stabbypossum_Spool_Envelope_Helpers.Fsck_Job);
   end Publish_Fsck;

   function Publish_Email
     (Base    : String;
      Message : Stabbypossum_JSON.Value;
      Event_ID : String := "") return Boolean is
     (Publish_Global_Object
        (Base, Stabbypossum_Spool_Envelope_Helpers.Email_Job, Message,
         Logical_ID =>
           Stable_Logical_ID ("notify-email", "", Event_ID)));

   function Publish_Instance_Policy_Probe
     (Base        : String;
      Remote_Host : String) return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Message : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
      Normalized_Host : constant String :=
        (if Remote_Host'Length <= Stabbypossum_URL_Helpers.Max_URL_Length
         then Stabbypossum_URL_Helpers.Normalize_Host (Remote_Host)
         else "");
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest
          ("instance-probe" & ASCII.NUL & Normalized_Host);
      Stable_ID : constant String := String (Digest);
   begin
      if Normalized_Host = "" then
         return False;
      end if;

      Stabbypossum_JSON.Set_Field (Message, "host", Normalized_Host);
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
         Stabbypossum_Spool_Envelope_Helpers.Instance_Policy_Probe_Job, "",
         Data, Stable_ID, V2_Due_After (0), Status);
      return Published_OK (Status);
   exception
      when others =>
         return False;
   end Publish_Instance_Policy_Probe;

   function Publish_Ntfy
     (Base    : String;
      UID     : String;
      Message : String;
      Event_ID : String := "") return Boolean
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
      Status : V2_Publication_Status;
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      Data := Stabbypossum_JSON.With_Field (Data, "config_ref", Stabbypossum_JSON.Create ("user.json#ntfy"));
      V2_Runtime.Publish
        (Base, Stabbypossum_Spool_Envelope_Helpers.Global_Scope, "",
         Stabbypossum_Spool_Envelope_Helpers.Ntfy_Job, UID, Data,
         Stable_Logical_ID ("notify-ntfy", UID, Event_ID),
         V2_Due_After (0), Status);
      return Published_OK (Status);
   end Publish_Ntfy;
end Stabbypossum_Queue_Publisher;
