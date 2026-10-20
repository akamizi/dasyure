with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Spool_Helpers;

package body Stabbypossum_Spool_V2_Runtime is
   Identifier : constant Stabbypossum_Spool_Helpers.V2_Queue_ID_String :=
     Stabbypossum_Spool_Helpers.V2_Queue_ID
       (Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds, 0);

   function Generation return String is (Identifier);
end Stabbypossum_Spool_V2_Runtime;
