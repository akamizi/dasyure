with Stabbypossum_JSON;
with Stabbypossum_Follow_Maturity_Helpers;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Follow_Maturity is
   type Evaluation_Result is record
      Decision : Stabbypossum_Follow_Maturity_Helpers.Maturity_Decision :=
        Stabbypossum_Follow_Maturity_Helpers.Insufficient;
      Authored_Posts    : Natural := 0;
      Pages_Examined    : Natural := 0;
      Activities_Checked : Natural := 0;
      Linked_Fetches    : Natural := 0;
      Last_Status       : Integer := 0;
   end record;

   function Evaluate
     (Config       : Stabbypossum_Server_Config.Server_Config;
      User         : Stabbypossum_Storage.User;
      Actor        : String;
      Actor_Object : Stabbypossum_JSON.Value) return Evaluation_Result;
end Stabbypossum_Follow_Maturity;
