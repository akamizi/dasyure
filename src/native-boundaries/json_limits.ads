package JSON_Limits with SPARK_Mode is
   pragma Pure;
   -- Backend capacity, not an ingress policy. A 2 MiB persisted timeline
   -- page plus a candidate mutation must serialize before the page boundary
   -- can reject an oversized replacement. HTTP/AP limits remain separate.
   Max_Input : constant := 4_194_304;
   Max_Depth : constant := 64;
   Max_Memory : constant := 8_388_608;
   type Check_Result is (Accepted, Input_Too_Large, Nesting_Too_Deep);
   function Check (Input : String) return Check_Result
     with Global => null,
       Post => (if Check'Result = Accepted then Input'Length <= Max_Input);
   function Fits (Used, Amount, Capacity : Natural) return Boolean
     with Global => null,
       Post => Fits'Result =
         (Used <= Capacity and then Amount <= Capacity - Used);
end JSON_Limits;
