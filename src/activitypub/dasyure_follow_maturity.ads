with Dasyure_JSON;
with Dasyure_Follow_Maturity_Helpers;
with Dasyure_Server_Config;
with Dasyure_Storage;

package Dasyure_Follow_Maturity is
   type Evaluation_Result is record
      Decision : Dasyure_Follow_Maturity_Helpers.Maturity_Decision :=
        Dasyure_Follow_Maturity_Helpers.Insufficient;
      Authored_Posts    : Natural := 0;
      Pages_Examined    : Natural := 0;
      Activities_Checked : Natural := 0;
      Linked_Fetches    : Natural := 0;
      Last_Status       : Integer := 0;
   end record;

   function Evaluate
     (Config       : Dasyure_Server_Config.Server_Config;
      User         : Dasyure_Storage.User;
      Actor        : String;
      Actor_Object : Dasyure_JSON.Value) return Evaluation_Result;
end Dasyure_Follow_Maturity;
