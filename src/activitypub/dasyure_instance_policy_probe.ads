with Dasyure_Server_Config;

package Dasyure_Instance_Policy_Probe is
   --  Runs all moderation probes for one remote host and persists the
   --  aggregate policy result. False means local/transient work should retry.
   function Process
     (Config      : Dasyure_Server_Config.Server_Config;
      Remote_Host : String) return Boolean;
end Dasyure_Instance_Policy_Probe;
