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

   function At_Validation
     (Inbound : Boolean;
      Rule    : Limit;
      Social  : Boolean;
      Waited  : Natural) return Gate_Action is
   begin
      if Inbound and then Is_Block (Rule) then
         return Stop;
      elsif Social then
         return Pass;
      elsif Waited < Rule.Latency then
         return Hold;
      elsif Inbound and then Rule.Maximum < Max_Count then
         return Queue_For_Rate;
      end if;
      return Pass;
   end At_Validation;

   function At_Rate
     (Rule   : Limit;
      Waited : Natural;
      Over   : Boolean) return Gate_Action is
   begin
      if Is_Block (Rule) then
         return Stop;
      elsif Waited >= Rule.Latency + Max_Rate_Wait_Seconds then
         return Stop;
      elsif Over then
         return Hold;
      end if;
      return Pass;
   end At_Rate;

end Stabbypossum_Remote_Policy;
