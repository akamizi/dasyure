package body Stabbypossum_Remote_Policy
  with SPARK_Mode
is
   function Harsher (A, B : Limit) return Limit is
      Slower : constant Limit := (if Rate_Below (A, B) then A else B);
   begin
      return (Latency => Natural'Max (A.Latency, B.Latency),
              Maximum => Slower.Maximum,
              Per     => Slower.Per);
   end Harsher;

   function For_Instance (Rule : Limit) return Limit is
   begin
      if Rule.Maximum = 0 then
         return (Latency => Max_Latency_Seconds, Maximum => 0,
                 Per => Rule.Per);
      end if;
      return Rule;
   end For_Instance;

   function Over_Maximum (Rule : Limit; Received : Natural) return Boolean is
   begin
      return Received >= Rule.Maximum;
   end Over_Maximum;

end Stabbypossum_Remote_Policy;
