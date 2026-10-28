package body Stabbypossum_Remote_Policy
  with SPARK_Mode
is
   function Harsher (A, B : Limit) return Limit is
      Slower : constant Limit := (if Rate_Below (A, B) then A else B);
   begin
      return (Latency => Natural'Max (A.Latency, B.Latency),
              Maximum => Slower.Maximum,
              Per     => Slower.Per,
              Expiry  => Natural'Min (A.Expiry, B.Expiry));
   end Harsher;

   function Prevailing
     (Has_Instance : Boolean;
      Instance     : Limit;
      Has_Account  : Boolean;
      Account      : Limit) return Limit is
   begin
      if Has_Instance and then Has_Account and then Is_Block (Account) then
         return Harsher (Instance, Account);
      elsif Has_Instance then
         return Instance;
      elsif Has_Account then
         return Account;
      end if;
      return No_Penalty;
   end Prevailing;

   function For_Instance (Rule : Limit) return Limit is
   begin
      if Rule.Maximum = 0 then
         return (Latency => Max_Latency_Seconds, Maximum => 0,
                 Per => Rule.Per, Expiry => 0);
      end if;
      return Rule;
   end For_Instance;

   function Over_Maximum (Rule : Limit; Received : Natural) return Boolean is
   begin
      return Received >= Rule.Maximum;
   end Over_Maximum;

   function At_Validation
     (Rule    : Limit;
      Social  : Boolean;
      Waited  : Natural;
      Counted : Boolean) return Gate_Action is
   begin
      if Is_Block (Rule) then
         return Stop;
      elsif Social then
         return Pass;
      elsif Counted then
         return (if Waited < Rule.Latency then Hold else Pass);
      elsif Rule.Maximum < Max_Count then
         return Queue_For_Rate;
      elsif Waited < Rule.Latency then
         return Hold;
      end if;
      return Pass;
   end At_Validation;

   function At_Rate
     (Rule    : Limit;
      In_Rate : Natural;
      Over    : Boolean) return Gate_Action is
   begin
      if Is_Block (Rule) then
         return Stop;
      elsif In_Rate >= Rule.Expiry then
         return Stop;
      elsif Over then
         return Hold;
      end if;
      return Pass;
   end At_Rate;

end Stabbypossum_Remote_Policy;
