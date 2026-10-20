with Stabbypossum_JSON;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Webfinger_Aliases is
   function List_JSON
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value;

   procedure Add
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Alias   : String;
      Success : out Boolean;
      Error   : out Stabbypossum_Storage.Text);

   procedure Remove
     (User    : Stabbypossum_Storage.User;
      Alias   : String;
      Success : out Boolean;
      Error   : out Stabbypossum_Storage.Text);

   function Resolve
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Account : String;
      Result  : out Stabbypossum_Storage.User) return Boolean;

   --  Runtime routing helpers.  Host checks are read-only scans of the
   --  canonical per-user alias state; no alternate authority becomes a
   --  canonical actor identity.
   function Host_Is_Configured_Alias
     (Config : Stabbypossum_Server_Config.Server_Config;
      Host   : String) return Boolean;

   function Recipient_Is_User_Alias
     (User      : Stabbypossum_Storage.User;
      Recipient : String) return Boolean;

   function Activity_Targets_User_Alias
     (User     : Stabbypossum_Storage.User;
      Activity : Stabbypossum_JSON.Value) return Boolean;

   function Activity_Targets_Configured_Alias
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Activity : Stabbypossum_JSON.Value) return Boolean;
end Stabbypossum_Webfinger_Aliases;
