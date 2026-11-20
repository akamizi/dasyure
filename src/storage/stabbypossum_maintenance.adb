with Ada.Exceptions;
with Ada.Strings.Unbounded;

with Stabbypossum_C2S_Idempotency;
with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Log;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_Retention;
with Stabbypossum_Storage;

package body Stabbypossum_Maintenance is

   --  The request: a flag and the configuration to purge with.  No I/O
   --  inside; the Runner purges outside it.
   protected Signal is
      procedure Ask (Config : Stabbypossum_Server_Config.Server_Config);
      entry Next (Config : out Stabbypossum_Server_Config.Server_Config);
      function Pending return Boolean;
   private
      Asked : Boolean := False;
      Saved : Stabbypossum_Server_Config.Server_Config;
   end Signal;

   protected body Signal is
      procedure Ask (Config : Stabbypossum_Server_Config.Server_Config) is
      begin
         Saved := Config;
         Asked := True;
      end Ask;

      entry Next (Config : out Stabbypossum_Server_Config.Server_Config)
        when Asked is
      begin
         Config := Saved;
         Asked := False;
      end Next;

      function Pending return Boolean is (Asked);
   end Signal;

   procedure Request_Purge (Config : Stabbypossum_Server_Config.Server_Config) is
   begin
      Signal.Ask (Config);
   end Request_Purge;

   function Purge_Pending return Boolean is (Signal.Pending);

   procedure Log
     (Error : Boolean; Event, Reason : String;
      Config : Stabbypossum_Server_Config.Server_Config;
      Retry : String := "false")
   is
      Extra : constant String :=
        Stabbypossum_Log.Field ("action", "purge")
        & Stabbypossum_Log.Field
          ("basedir", Ada.Strings.Unbounded.To_String (Config.Basedir))
        & Stabbypossum_Log.Field ("retry", Retry);
   begin
      if Error then
         Stabbypossum_Log.Error_XULF
           (Context => "queue.maintenance", Event => Event, Reason => Reason,
            File => "src/storage/stabbypossum_maintenance.adb", Line => 1,
            Site => "xulf-4b8e1d27-9c63-4a05-b2f7-6e0d3a9c5b18",
            Extra => Extra, Required_Fields => "action,basedir,retry");
      else
         Stabbypossum_Log.Info_XULF
           (Context => "queue.maintenance", Event => Event, Reason => Reason,
            File => "src/storage/stabbypossum_maintenance.adb", Line => 2,
            Site => "xulf-8d3a6f50-2e71-4c9b-a4d8-1f5b7e0c3a96",
            Extra => Extra, Required_Fields => "action,basedir,retry");
      end if;
   end Log;

   task body Runner is
      Config : Stabbypossum_Server_Config.Server_Config;
   begin
      loop
         Signal.Next (Config);
         begin
            Log (False, "started", "purge-start", Config);
            if not Stabbypossum_Spool_Retention.Purge_Folder
              (Config, Stabbypossum_Spool_Helpers.V2_Terminal,
               Config.Spool_Terminal_Retention_Days)
            then
               Log (True, "failed", "spool-terminal-purge-failed", Config,
                    "next-purge");
            end if;
            if not Stabbypossum_Storage.Purge_All (Config) then
               Log (True, "failed", "purge-failed", Config, "next-purge");
            end if;
            --  The C2S identities kept an hour after their request: what
            --  expired goes, read from its expiry entries only.
            declare
               Removed : Natural;
            begin
               Stabbypossum_C2S_Idempotency.Sweep
                 (Ada.Strings.Unbounded.To_String (Config.Basedir),
                  Stabbypossum_Spool_V2_Runtime.Generation,
                  Long_Long_Integer
                    (Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds),
                  Removed);
               if Removed > 0 then
                  Log (False, "c2s-identities-expired",
                       "expired-markers-removed", Config);
               end if;
            end;
            Log (False, "finished", "purge-end", Config);
         exception
            when Error : others =>
               --  One purge failed; the task stays for the next.
               Stabbypossum_Log.Error_XULF
                 (Context => "queue.maintenance", Event => "failed",
                  Reason => Ada.Exceptions.Exception_Name (Error),
                  File => "src/storage/stabbypossum_maintenance.adb",
                  Line => 3,
                  Site => "xulf-0e5c9b72-7a14-4d38-8f26-3b9d1c6e4a07",
                  Extra => Stabbypossum_Log.Field ("action", "purge")
                    & Stabbypossum_Log.Field ("retry", "next-purge"),
                  Required_Fields => "action,retry");
         end;
      end loop;
   end Runner;

end Stabbypossum_Maintenance;
