with Ada.Exceptions;
with Ada.Strings.Unbounded;

with Dasyure_C2S_Idempotency;
with Dasyure_Durable_Spool.V2;
with Dasyure_Log;
with Dasyure_Spool_V2_Runtime;
with Dasyure_Spool_Helpers;
with Dasyure_Spool_Retention;
with Dasyure_Storage;

package body Dasyure_Maintenance is

   --  The request: a flag and the configuration to purge with.  No I/O
   --  inside; the Runner purges outside it.
   protected Signal is
      procedure Ask (Config : Dasyure_Server_Config.Server_Config);
      entry Next (Config : out Dasyure_Server_Config.Server_Config);
      function Pending return Boolean;
   private
      Asked : Boolean := False;
      Saved : Dasyure_Server_Config.Server_Config;
   end Signal;

   protected body Signal is
      procedure Ask (Config : Dasyure_Server_Config.Server_Config) is
      begin
         Saved := Config;
         Asked := True;
      end Ask;

      entry Next (Config : out Dasyure_Server_Config.Server_Config)
        when Asked is
      begin
         Config := Saved;
         Asked := False;
      end Next;

      function Pending return Boolean is (Asked);
   end Signal;

   procedure Request_Purge (Config : Dasyure_Server_Config.Server_Config) is
   begin
      Signal.Ask (Config);
   end Request_Purge;

   function Purge_Pending return Boolean is (Signal.Pending);

   procedure Log
     (Error : Boolean; Event, Reason : String;
      Config : Dasyure_Server_Config.Server_Config;
      Retry : String := "false")
   is
      Extra : constant String :=
        Dasyure_Log.Field ("action", "purge")
        & Dasyure_Log.Field
          ("basedir", Ada.Strings.Unbounded.To_String (Config.Basedir))
        & Dasyure_Log.Field ("retry", Retry);
   begin
      if Error then
         Dasyure_Log.Error_XULF
           (Context => "queue.maintenance", Event => Event, Reason => Reason,
            File => "src/storage/dasyure_maintenance.adb", Line => 1,
            Site => "xulf-4b8e1d27-9c63-4a05-b2f7-6e0d3a9c5b18",
            Extra => Extra, Required_Fields => "action,basedir,retry");
      else
         Dasyure_Log.Info_XULF
           (Context => "queue.maintenance", Event => Event, Reason => Reason,
            File => "src/storage/dasyure_maintenance.adb", Line => 2,
            Site => "xulf-8d3a6f50-2e71-4c9b-a4d8-1f5b7e0c3a96",
            Extra => Extra, Required_Fields => "action,basedir,retry");
      end if;
   end Log;

   task body Runner is
      Config : Dasyure_Server_Config.Server_Config;
   begin
      loop
         Signal.Next (Config);
         begin
            Log (False, "started", "purge-start", Config);
            if not Dasyure_Spool_Retention.Purge_Folder
              (Config, Dasyure_Spool_Helpers.V2_Terminal,
               Config.Spool_Terminal_Retention_Days)
            then
               Log (True, "failed", "spool-terminal-purge-failed", Config,
                    "next-purge");
            end if;
            if not Dasyure_Storage.Purge_All (Config) then
               Log (True, "failed", "purge-failed", Config, "next-purge");
            end if;
            --  The C2S identities kept an hour after their request: what
            --  expired goes, read from its expiry entries only.
            declare
               Removed : Natural;
            begin
               Dasyure_C2S_Idempotency.Sweep
                 (Ada.Strings.Unbounded.To_String (Config.Basedir),
                  Dasyure_Spool_V2_Runtime.Generation,
                  Long_Long_Integer
                    (Dasyure_Durable_Spool.V2.Current_Unix_Microseconds),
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
               Dasyure_Log.Error_XULF
                 (Context => "queue.maintenance", Event => "failed",
                  Reason => Ada.Exceptions.Exception_Name (Error),
                  File => "src/storage/dasyure_maintenance.adb",
                  Line => 3,
                  Site => "xulf-0e5c9b72-7a14-4d38-8f26-3b9d1c6e4a07",
                  Extra => Dasyure_Log.Field ("action", "purge")
                    & Dasyure_Log.Field ("retry", "next-purge"),
                  Required_Fields => "action,retry");
         end;
      end loop;
   end Runner;

end Dasyure_Maintenance;
