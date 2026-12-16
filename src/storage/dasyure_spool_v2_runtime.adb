with Dasyure_Durable_Spool.V2;
with Dasyure_Spool_Helpers;

package body Dasyure_Spool_V2_Runtime is
   Identifier : constant Dasyure_Spool_Helpers.V2_Queue_ID_String :=
     Dasyure_Spool_Helpers.V2_Queue_ID
       (Dasyure_Durable_Spool.V2.Current_Unix_Microseconds, 0);

   function Generation return String is (Identifier);
end Dasyure_Spool_V2_Runtime;
