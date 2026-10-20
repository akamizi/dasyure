package Stabbypossum_CLI_Spool_Boundary is
   type Boundary_Status is
     (Activation_Not_Required,
      Activation_Ready,
      Activation_Failed);

   --  True exactly for one-shot commands which can publish or consume
   --  authoritative spool-v2 work.  The application calls Prepare once,
   --  before dispatch, so no command may perform its first durable side
   --  effect and only then discover that the cutover barrier is unavailable.
   function Requires_Activation (Command : String) return Boolean;

   procedure Prepare
     (Command : String;
      Base    : String;
      Status  : out Boundary_Status);
end Stabbypossum_CLI_Spool_Boundary;
