with Stabbypossum_Log;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_V2_Activation;

package body Stabbypossum_CLI_Spool_Boundary is
   function Requires_Activation (Command : String) return Boolean is
     (Command in
        "queue"
        | "purge"
        | "poll_hashtag_rss"
        | "update"
        | "migrate"
        | "alias"
        | "ping"
        | "follow"
        | "unfollow"
        | "refresh"
        | "repair_following"
        | "like"
        | "unlike"
        | "emoji-react"
        | "emoji-unreact"
        | "boost"
        | "announce"
        | "assist"
        | "unboost"
        | "question"
        | "note"
        | "note_unlisted"
        | "note_mention"
        | "note_followers"
        | "insert"
        | "request2"
        | "collect_replies"
        | "collect_outbox"
        | "import_csv"
        | "import_list");

   procedure Prepare
     (Command : String;
      Base    : String;
      Status  : out Boundary_Status)
   is
      use type Stabbypossum_Spool_V2_Activation.Activation_Status;
      Config : Stabbypossum_Server_Config.Server_Config;
      Activation : Stabbypossum_Spool_V2_Activation.Activation_Status;
   begin
      if not Requires_Activation (Command) then
         Status := Activation_Not_Required;
         return;
      elsif Base = "" then
         Status := Activation_Failed;
         return;
      end if;

      Config := Stabbypossum_Server_Config.Load (Base);
      Stabbypossum_Spool_V2_Activation.Prepare (Config, Activation);
      if Activation = Stabbypossum_Spool_V2_Activation.Activation_Ready then
         Status := Activation_Ready;
         return;
      end if;

      Status := Activation_Failed;
      Stabbypossum_Log.Error_XULF
        (Context => "app.cli-spool-boundary",
         Event   => "blocked",
         Reason  => "authoritative-spool-unavailable",
         File    => "src/app/stabbypossum_cli_spool_boundary.adb",
         Line    => 1,
         Site    => "xulf-802e94d6-62bc-47ac-942c-3a41a3975843",
         Extra   =>
           Stabbypossum_Log.Field ("action", "prepare-spool-v2")
           & Stabbypossum_Log.Field ("command", Command)
           & Stabbypossum_Log.Field ("basedir", Base)
           & Stabbypossum_Log.Field
             ("status",
              Stabbypossum_Spool_V2_Activation.Activation_Status'Image
                (Activation))
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "action,command,basedir,status,retry");
   exception
      when others =>
         Status := Activation_Failed;
         Stabbypossum_Log.Error_XULF
           (Context => "app.cli-spool-boundary",
            Event   => "blocked",
            Reason  => "activation-exception",
            File    => "src/app/stabbypossum_cli_spool_boundary.adb",
            Line    => 1,
            Site    => "xulf-c2ff53de-0442-4c68-b98f-e6fc9d7f0e02",
            Extra   =>
              Stabbypossum_Log.Field ("action", "prepare-spool-v2")
              & Stabbypossum_Log.Field ("command", Command)
              & Stabbypossum_Log.Field ("basedir", Base)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "action,command,basedir,retry");
   end Prepare;
end Stabbypossum_CLI_Spool_Boundary;
