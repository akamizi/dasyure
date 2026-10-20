with Stabbypossum_Server_Config;

package Stabbypossum_Spool_V2_Activation is
   type Activation_Status is
     (Activation_Ready,
      Activation_Recovery_Failed,
      Activation_IO_Error);

   --  Ensures the durable spool's complete partition layout exists --
   --  creating any missing directory -- and that every partition recovers
   --  cleanly. Success is the only condition under which HTTP producers and
   --  background workers may start. There is no migration and no
   --  activation marker: the spool has exactly one on-disk generation.
   procedure Prepare
     (Config : Stabbypossum_Server_Config.Server_Config;
      Status : out Activation_Status);
end Stabbypossum_Spool_V2_Activation;
