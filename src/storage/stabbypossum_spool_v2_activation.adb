with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_FS;
with Stabbypossum_FS_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_IO.V2;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_Storage;

package body Stabbypossum_Spool_V2_Activation is
   use type Stabbypossum_Durable_Spool.V2.Open_Status;
   use type Stabbypossum_FS.Filesystem_Entry_Kind;
   use type Stabbypossum_Spool_Helpers.V2_Partition_Kind;

   function Join (Left, Right : String) return String is
     (Ada.Directories.Compose (Left, Right));

   function Recover_All
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
      Root : constant String := Join (Base, "spool");
      Complete : Boolean := True;

      function Open_Work (UID : String; Global : Boolean) return Boolean is
         Queue : Stabbypossum_Durable_Spool.V2.Queue_Handle;
         Result : Stabbypossum_Durable_Spool.V2.Open_Status;
      begin
         Stabbypossum_Durable_Spool.V2.Open_Queue
           (Base       => Base,
            Scope      =>
              (if Global
               then Stabbypossum_Spool_Envelope_Helpers.Global_Scope
               else Stabbypossum_Spool_Envelope_Helpers.User_Scope),
            UID        => UID,
            Generation => Stabbypossum_Spool_V2_Runtime.Generation,
            Now_Us     =>
              Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
            Queue      => Queue,
            Status     => Result);
         return Result = Stabbypossum_Durable_Spool.V2.Queue_Ready;
      exception
         when others =>
            return False;
      end Open_Work;

      function Open_Local
        (UID      : String;
         Timeline : Stabbypossum_Spool_Helpers.V2_Local_Timeline)
         return Boolean
      is
         Queue : Stabbypossum_Durable_Spool.V2.Queue_Handle;
         Result : Stabbypossum_Durable_Spool.V2.Open_Status;
      begin
         Stabbypossum_Durable_Spool.V2.Open_Local_Queue
           (Base       => Base,
            UID        => UID,
            Timeline   => Timeline,
            Generation => Stabbypossum_Spool_V2_Runtime.Generation,
            Now_Us     =>
              Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
            Queue      => Queue,
            Status     => Result);
         return Result = Stabbypossum_Durable_Spool.V2.Queue_Ready;
      exception
         when others =>
            return False;
      end Open_Local;

      --  This scan sees whatever is really on disk, including a stray or
      --  legacy entry no live code writes anymore (an old ACTIVE marker
      --  file, an unrelated dotfile, a partition name from a retired
      --  scheme). None of that may block startup: every partition this
      --  process actually needs was already created/recovered above by
      --  Open_Work/Ensure_User, which self-heal. This pass only recovers
      --  additional partitions found on disk; an entry it does not
      --  recognize is logged and skipped, never fatal.
      procedure Recover_Existing
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         pragma Unreferenced (Path);
         Partition : Stabbypossum_Spool_Helpers.V2_Partition_Kind;
         UID : Unbounded_String;

         procedure Skip (Reason : String) is
         begin
            Stabbypossum_Log.Debug_XULF
              (Context => "spool-v2.activation",
               Event   => "recover-scan-skip",
               Reason  => Reason,
               File    => "src/storage/stabbypossum_spool_v2_activation.adb",
               Line    => 1,
               Site    => "xulf-3e2b7b1a-9a3e-4a4d-9a1f-2e8b6f2a9d10",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "recover-existing")
                 & Stabbypossum_Log.Field ("name", Name)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "action,name,retry");
         end Skip;
      begin
         if Kind /= Stabbypossum_FS_Helpers.Entry_Directory then
            Skip ("not-a-directory");
            return;
         end if;

         Partition := Stabbypossum_Spool_Helpers.Parse_V2_Partition (Name);
         if Partition = Stabbypossum_Spool_Helpers.V2_Invalid_Partition then
            Skip ("unrecognized-partition-name");
            return;
         end if;
         UID := To_Unbounded_String
           (Stabbypossum_Spool_Helpers.V2_Partition_UID (Name));
         case Partition is
            when Stabbypossum_Spool_Helpers.V2_Global_Work_Partition =>
               if not Open_Work ("", True) then
                  Skip ("global-work-recovery-failed");
               end if;
            when Stabbypossum_Spool_Helpers.V2_User_Work_Partition =>
               if not Open_Work (To_String (UID), False) then
                  Skip ("user-work-recovery-failed");
               end if;
            when Stabbypossum_Spool_Helpers.V2_Local_Federated_Partition =>
               if not Open_Local
                 ("", Stabbypossum_Spool_Helpers.V2_Local_Federated)
               then
                  Skip ("federated-recovery-failed");
               end if;
            when Stabbypossum_Spool_Helpers.V2_Local_Home_Partition =>
               if not Open_Local
                 (To_String (UID), Stabbypossum_Spool_Helpers.V2_Local_Home)
               then
                  Skip ("home-recovery-failed");
               end if;
            when Stabbypossum_Spool_Helpers.V2_Local_Notifications_Partition =>
               if not Open_Local
                 (To_String (UID),
                  Stabbypossum_Spool_Helpers.V2_Local_Notifications)
               then
                  Skip ("notifications-recovery-failed");
               end if;
            when Stabbypossum_Spool_Helpers.V2_Local_Groups_Partition =>
               if not Open_Local
                 (To_String (UID), Stabbypossum_Spool_Helpers.V2_Local_Groups)
               then
                  Skip ("blog-recovery-failed");
               end if;
            when Stabbypossum_Spool_Helpers.V2_Local_Authored_Partition =>
               if not Open_Local
                 (To_String (UID), Stabbypossum_Spool_Helpers.V2_Local_Authored)
               then
                  Skip ("authored-recovery-failed");
               end if;
            when Stabbypossum_Spool_Helpers.V2_Invalid_Partition =>
               Skip ("unrecognized-partition-name");
         end case;
      exception
         when others =>
            Skip ("exception");
      end Recover_Existing;

      --  A directory under user/ that is not (yet, or no longer) a real
      --  user is skipped, not a startup failure: this pass only ensures
      --  the layout for users that do resolve, self-healing whatever a
      --  real user is missing.
      procedure Ensure_User (Path : String) is
         UID : constant String := Ada.Directories.Simple_Name (Path);
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User (Config, UID, User) then
            Stabbypossum_Log.Debug_XULF
              (Context => "spool-v2.activation",
               Event   => "ensure-user-skip",
               Reason  => "not-a-user-directory",
               File    => "src/storage/stabbypossum_spool_v2_activation.adb",
               Line    => 1,
               Site    => "xulf-6a1c8b3d-4f5e-4a6b-8c7d-9e0f1a2b3c4d",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "ensure-user")
                 & Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "action,uid,retry");
            return;
         end if;

         if not Open_Work (UID, False)
           or else not Open_Local
             (UID, Stabbypossum_Spool_Helpers.V2_Local_Home)
           or else not Open_Local
             (UID, Stabbypossum_Spool_Helpers.V2_Local_Notifications)
           or else not Open_Local
             (UID, Stabbypossum_Spool_Helpers.V2_Local_Groups)
           or else not Open_Local
             (UID, Stabbypossum_Spool_Helpers.V2_Local_Authored)
         then
            Complete := False;
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.activation",
               Event   => "ensure-user-failed",
               Reason  => "partition-layout-not-durable",
               File    => "src/storage/stabbypossum_spool_v2_activation.adb",
               Line    => 1,
               Site    => "xulf-7b2d9c4e-5a6f-4b7c-9d8e-0f1a2b3c4d5e",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "ensure-user")
                 & Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("retry", "true"));
         end if;
      exception
         when others =>
            Complete := False;
            Stabbypossum_Log.Error_XULF
              (Context => "spool-v2.activation",
               Event   => "ensure-user-failed",
               Reason  => "exception",
               File    => "src/storage/stabbypossum_spool_v2_activation.adb",
               Line    => 1,
               Site    => "xulf-8c3e0d5f-6b7a-4c8d-9e0f-1a2b3c4d5e6f",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "ensure-user")
                 & Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("retry", "true"));
      end Ensure_User;
   begin
      if not Open_Work ("", True)
        or else not Open_Local
          ("", Stabbypossum_Spool_Helpers.V2_Local_Federated)
      then
         return False;
      end if;
      if not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
        (Join (Base, "user"), Ensure_User'Access)
      then
         return False;
      end if;
      if not Stabbypossum_FS.Scan_Immediate_Entries_Under
        (Root, Recover_Existing'Access)
      then
         return False;
      end if;
      return Complete;
   exception
      when others =>
         return False;
   end Recover_All;

   procedure Prepare
     (Config : Stabbypossum_Server_Config.Server_Config;
      Status : out Activation_Status)
   is
   begin
      Status := Activation_IO_Error;
      --  First of all, build the layout this release expects and drain
      --  what older releases left behind.  Everything after this point,
      --  the recovery included, then sees one shape only.
      Stabbypossum_Spool_IO.V2.Normalize_Layout
        (Base       => To_String (Config.Basedir),
         Generation => Stabbypossum_Spool_V2_Runtime.Generation,
         Now_Us     => Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds);
      if not Recover_All (Config) then
         Status := Activation_Recovery_Failed;
         return;
      end if;

      Status := Activation_Ready;
      Stabbypossum_Log.Info_XULF
        (Context => "spool-v2.activation",
         Event   => "complete",
         Reason  => "layout-durable",
         File    => "src/storage/stabbypossum_spool_v2_activation.adb",
         Line    => 1,
         Site    => "xulf-c030737f-c1bd-49f6-bb7d-77534660d050",
         Extra   =>
           Stabbypossum_Log.Field ("action", "activate-spool")
           & Stabbypossum_Log.Field
             ("generation", Stabbypossum_Spool_V2_Runtime.Generation)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "action,generation,retry");
   exception
      when others =>
         Status := Activation_IO_Error;
   end Prepare;
end Stabbypossum_Spool_V2_Activation;
