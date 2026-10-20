with Stabbypossum_JSON;

with Stabbypossum_Server_Config;

package Stabbypossum_Email_Delivery is
   type Delivery_Result is (Skipped, Sent, Failed);

   --  Email delivery is deliberately opt-in.  An installation without an
   --  SMTP URL has no implicit dependency on a local MTA.
   function Enabled
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean;

   --  Deliver one already-authorized email job.  Skipped is a successful
   --  terminal outcome for configurations where email delivery is disabled.
   function Send
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Mailinfo : Stabbypossum_JSON.Value) return Delivery_Result;
end Stabbypossum_Email_Delivery;
