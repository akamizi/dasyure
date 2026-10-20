package body Stabbypossum_Account_Block_Helpers
  with SPARK_Mode
is
   function Is_Account_Block_Rejection
     (Status : Integer) return Boolean
   is
   begin
      return Status = 410;
   end Is_Account_Block_Rejection;

   function Next_Rejection_Count
     (Current : Natural;
      Event   : Account_Block_Event) return Natural
   is
   begin
      if Event /= Delivery_Block_Rejected then
         return 0;
      elsif Current = Natural'Last then
         return Natural'Last;
      else
         return Current + 1;
      end if;
   end Next_Rejection_Count;

   function Select_Action
     (Event                 : Account_Block_Event;
      Rejections_After      : Natural;
      Target_Valid          : Boolean;
      Instance_Blocked      : Boolean;
      Manually_Blocked      : Boolean;
      Automatically_Blocked : Boolean) return Account_Block_Action
   is
   begin
      if not Target_Valid then
         return Keep_State;
      elsif Event = Remote_Unblock and then Automatically_Blocked then
         return Remove_Automatic_Block;
      elsif Event = Delivery_Accepted then
         return Reset_Rejections;
      elsif Instance_Blocked
        or else Manually_Blocked
        or else Automatically_Blocked
      then
         return Keep_State;
      elsif Event = Remote_Block then
         return Create_Automatic_Block;
      elsif Event = Follow_Maturity_Failed then
         return Create_Automatic_Block;
      elsif Event = Delivery_Block_Rejected
        and then Rejections_After >= Auto_Block_Rejection_Threshold
      then
         return Create_Automatic_Block;
      elsif Event = Delivery_Block_Rejected then
         return Increment_Rejections;
      else
         return Keep_State;
      end if;
   end Select_Action;
end Stabbypossum_Account_Block_Helpers;
