with Ada.Calendar;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_FS;
with Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Purge;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Storage;

package body Stabbypossum_Spool_Retention is
   use type Ada.Calendar.Time;
   use type Stabbypossum_Spool_Helpers.V2_Spool_State;

   function Purge_Folder
     (Config       : Stabbypossum_Server_Config.Server_Config;
      Folder       : Stabbypossum_Spool_Helpers.V2_Final_State;
      Max_Age_Days : Natural) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
      Spool_Root : constant String :=
        Ada.Directories.Compose (Base, "spool");
      Retention_Days : constant Natural := Max_Age_Days;
      Context_Name : constant String :=
        "spool."
        & Stabbypossum_Spool_Helpers.V2_State_Directory_Name (Folder);
      Cutoff : constant Ada.Calendar.Time :=
        Ada.Calendar.Clock - Duration (Retention_Days) * 86_400.0;
      Removed  : Natural := 0;
      Retained : Natural := 0;
      Failures : Natural := 0;
      --  Terminal also keeps at most this many per partition: past it,
      --  the oldest go, whatever their age.
      Max_Items : constant Natural :=
        (if Folder = Stabbypossum_Spool_Helpers.V2_Terminal
         then Config.Spool_Terminal_Max_Items else 0);

      type Kept_Item is record
         Path     : Unbounded_String;
         Modified : Ada.Calendar.Time;
      end record;
      function Older (Left, Right : Kept_Item) return Boolean is
        (Left.Modified < Right.Modified);
      package Kept_Vectors is new Ada.Containers.Vectors
        (Index_Type => Positive, Element_Type => Kept_Item);
      package Kept_Sorting is new Kept_Vectors.Generic_Sorting (Older);
      --  What one partition's walk kept, for its count limit.
      Kept : Kept_Vectors.Vector;
      --  A payload about a row with Purge does not wait for its age.
      Purged : constant Stabbypossum_Purge.Target_Vectors.Vector :=
        (if Folder = Stabbypossum_Spool_Helpers.V2_Terminal
         then Stabbypossum_Purge.Targets (Config, Pending_Only => False)
         else Stabbypossum_Purge.Target_Vectors.Empty_Vector);

      --  Nor one that names a post the administrator erased within the
      --  retention: what reached terminal before the erase is no older
      --  than that.  One that arrives later names a post this server no
      --  longer stores, and goes with its age, like any other.
      Erased : constant Stabbypossum_JSON.Value :=
        (if Folder = Stabbypossum_Spool_Helpers.V2_Terminal
         then Stabbypossum_Storage.Erased_Since (Config, Cutoff)
         else Stabbypossum_JSON.Create_Array);

      function Purged_Payload (Path : String) return Boolean is
      begin
         if Purged.Is_Empty and then Stabbypossum_JSON.Length (Erased) = 0
         then
            return False;
         end if;
         --  Every needle in one read, a slice at a time: a payload read
         --  whole left the largest on this thread's secondary stack for
         --  good.
         declare
            Needles  : Stabbypossum_FS.Needle_List
              (1 .. Natural (Purged.Length)
                    + Stabbypossum_JSON.Length (Erased));
            Next     : Positive := 1;
            Readable : Boolean;
            Found    : Boolean;
         begin
            for Item of Purged loop
               Needles (Next) :=
                 To_Unbounded_String (Stabbypossum_Purge.Needle (Item));
               Next := Next + 1;
            end loop;
            for Index in 1 .. Stabbypossum_JSON.Length (Erased) loop
               Needles (Next) := To_Unbounded_String
                 (Stabbypossum_JSON.As_String
                    (Stabbypossum_JSON.Element (Erased, Index)));
               Next := Next + 1;
            end loop;
            Found := Stabbypossum_FS.Contains_Any_Under
              (Base, Path, Needles, Readable);
            if not Readable then
               --  Counted, and the sweep's line says it is incomplete.
               Failures := Failures + 1;
            end if;
            return Found;
         end;
      end Purged_Payload;

      --  One decision per payload, and the only one this folder has:
      --  old enough to go, or stays where it is.
      procedure Decide (Path : String) is
      begin
         declare
            Modified : constant Ada.Calendar.Time :=
              Stabbypossum_FS.Modification_Time (Path);
            Age_Days : constant Natural :=
              Natural (Duration'Max (0.0, Ada.Calendar.Clock - Modified)
                       / 86_400.0);
         begin
            if Modified > Cutoff and then not Purged_Payload (Path) then
               Retained := Retained + 1;
               if Max_Items > 0 then
                  Kept.Append (Kept_Item'(To_Unbounded_String (Path), Modified));
               end if;
            elsif Stabbypossum_FS.Durable_Delete_File_Under (Base, Path) then
               Removed := Removed + 1;
               Stabbypossum_Log.Info_XULF
                 (Context => Context_Name,
                  Event   => "removed",
                  Reason  => "payload-retired",
                  File    => "src/storage/stabbypossum_spool_retention.adb",
                  Line    => 1,
                  Site    => "xulf-3c6e8a41-9d27-4b5f-8e1a-6f2c4d9b7a53",
                  Extra   =>
                    Stabbypossum_Log.Field ("path", Path)
                    & Stabbypossum_Log.Field ("age-days", Age_Days)
                    & Stabbypossum_Log.Field ("retention-days", Retention_Days)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "path,age-days,retention-days,retry");
            else
               Failures := Failures + 1;
               Stabbypossum_Log.Error_XULF
                 (Context => Context_Name,
                  Event   => "remove-failed",
                  Reason  => "delete-failed",
                  File    => "src/storage/stabbypossum_spool_retention.adb",
                  Line    => 1,
                  Site    => "xulf-8b1d5f92-4a6c-4e37-9c0d-2f7e3a6b5c48",
                  Extra   =>
                    Stabbypossum_Log.Field ("path", Path)
                    & Stabbypossum_Log.Field ("age-days", Age_Days)
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "path,age-days,retry");
            end if;
         end;
      exception
         when others =>
            Failures := Failures + 1;
      end Decide;

      --  The three final folders are bucketed by month and sharded
      --  inside the bucket, so the payloads are two levels below the
      --  folder: <folder>/<YYYYMM>/<shard>/<queue-id>.json.  The first
      --  version of this walk looked for ordinary files directly under
      --  the folder and therefore found none, ever.
      procedure Walk_Shard (Shard : String) is
      begin
         if not Stabbypossum_FS.Scan_Immediate_Files_Under
           (Shard, Decide'Access)
         then
            Failures := Failures + 1;
         end if;
      end Walk_Shard;

      procedure Walk_Bucket (Bucket : String) is
      begin
         if not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
           (Bucket, Walk_Shard'Access)
         then
            Failures := Failures + 1;
         end if;
      end Walk_Bucket;

      procedure Walk_Partition (Partition : String) is
         Root : constant String :=
           Ada.Directories.Compose
             (Partition,
              Stabbypossum_Spool_Helpers.V2_State_Directory_Name (Folder));
      begin
         if not Stabbypossum_FS.Exists (Root) then
            return;
         end if;
         Kept.Clear;
         if not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
           (Root, Walk_Bucket'Access)
         then
            Failures := Failures + 1;
         end if;
         if Max_Items > 0 and then Natural (Kept.Length) > Max_Items then
            Kept_Sorting.Sort (Kept);
            for Index in 1 .. Natural (Kept.Length) - Max_Items loop
               declare
                  Path : constant String := To_String (Kept (Index).Path);
               begin
                  if Stabbypossum_FS.Durable_Delete_File_Under (Base, Path)
                  then
                     Removed := Removed + 1;
                     Retained := Retained - 1;
                  else
                     Failures := Failures + 1;
                     Stabbypossum_Log.Error_XULF
                       (Context => Context_Name,
                        Event   => "remove-failed",
                        Reason  => "delete-failed",
                        File    => "src/storage/stabbypossum_spool_retention.adb",
                        Line    => 2,
                        Site    => "xulf-2e7c4a91-5d38-4b06-9f1a-8c3e6b0d4f57",
                        Extra   =>
                          Stabbypossum_Log.Field ("path", Path)
                          & Stabbypossum_Log.Field ("max-items", Max_Items)
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "path,max-items,retry");
                  end if;
               end;
            end loop;
         end if;
         Kept.Clear;
      end Walk_Partition;
   begin
      if not Stabbypossum_FS.Exists (Spool_Root) then
         return True;
      end if;

      if not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
        (Spool_Root, Walk_Partition'Access)
      then
         Failures := Failures + 1;
      end if;

      --  Said at DEBUG when it found nothing to do, so an idle instance
      --  does not write an hourly line saying so, and at INFO the moment
      --  it removes anything.
      if Removed > 0 or else Failures > 0 then
         Stabbypossum_Log.Info_XULF
           (Context => Context_Name,
            Event   => "finished",
            Reason  => (if Failures = 0 then "sweep-complete"
                        else "sweep-incomplete"),
            File    => "src/storage/stabbypossum_spool_retention.adb",
            Line    => 1,
            Site    => "xulf-6d4f2a83-1c9b-4e58-b7a0-5e3c8f1d9b26",
            Extra   =>
              Stabbypossum_Log.Field ("removed", Removed)
              & Stabbypossum_Log.Field ("retained", Retained)
              & Stabbypossum_Log.Field ("failures", Failures)
              & Stabbypossum_Log.Field ("retention-days", Retention_Days)
              & Stabbypossum_Log.Field
                ("retry", (if Failures = 0 then "false" else "true")),
            Required_Fields =>
              "removed,retained,failures,retention-days,retry");
      else
         Stabbypossum_Log.Debug_XULF
           (Context => Context_Name,
            Event   => "finished",
            Reason  => "sweep-complete",
            File    => "src/storage/stabbypossum_spool_retention.adb",
            Line    => 1,
            Site    => "xulf-9f2b7c40-3e81-4d6a-95c2-7a4e1b08d3f5",
            Extra   =>
              Stabbypossum_Log.Field ("removed", Removed)
              & Stabbypossum_Log.Field ("retained", Retained)
              & Stabbypossum_Log.Field ("retention-days", Retention_Days),
            Required_Fields => "removed,retained,retention-days");
      end if;

      return Failures = 0;
   exception
      when others =>
         return False;
   end Purge_Folder;
end Stabbypossum_Spool_Retention;
