with Dasyure_JSON;

with Dasyure_Server_Config;
with Dasyure_Storage;

package Dasyure_Webfinger_Aliases is
   function List_JSON
     (User : Dasyure_Storage.User) return Dasyure_JSON.Value;

   procedure Add
     (Config  : Dasyure_Server_Config.Server_Config;
      User    : Dasyure_Storage.User;
      Alias   : String;
      Success : out Boolean;
      Error   : out Dasyure_Storage.Text);

   procedure Remove
     (User    : Dasyure_Storage.User;
      Alias   : String;
      Success : out Boolean;
      Error   : out Dasyure_Storage.Text);

   function Resolve
     (Config  : Dasyure_Server_Config.Server_Config;
      Account : String;
      Result  : out Dasyure_Storage.User) return Boolean;

   --  Runtime routing helpers.  Host checks are read-only scans of the
   --  canonical per-user alias state; no alternate authority becomes a
   --  canonical actor identity.
   function Host_Is_Configured_Alias
     (Config : Dasyure_Server_Config.Server_Config;
      Host   : String) return Boolean;

   function Recipient_Is_User_Alias
     (User      : Dasyure_Storage.User;
      Recipient : String) return Boolean;

   function Activity_Targets_User_Alias
     (User     : Dasyure_Storage.User;
      Activity : Dasyure_JSON.Value) return Boolean;

   function Activity_Targets_Configured_Alias
     (Config   : Dasyure_Server_Config.Server_Config;
      Activity : Dasyure_JSON.Value) return Boolean;
end Dasyure_Webfinger_Aliases;
