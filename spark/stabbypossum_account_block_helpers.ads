package Stabbypossum_Account_Block_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Auto_Block_Rejection_Threshold : constant Positive := 3;

   type Account_Block_Event is
     (Delivery_Accepted,
      Delivery_Block_Rejected,
      Remote_Block,
      Remote_Unblock,
      Follow_Maturity_Failed);

   type Account_Block_Action is
     (Keep_State,
      Reset_Rejections,
      Increment_Rejections,
      Create_Automatic_Block,
      Remove_Automatic_Block);

   function Is_Account_Block_Rejection
     (Status : Integer) return Boolean
   with
     Global => null,
     Post => Is_Account_Block_Rejection'Result = (Status = 410);

   function Next_Rejection_Count
     (Current : Natural;
      Event   : Account_Block_Event) return Natural
   with
     Global => null,
     Post =>
       Next_Rejection_Count'Result =
         (if Event = Delivery_Block_Rejected
          then (if Current = Natural'Last then Natural'Last else Current + 1)
          else 0);

   function Select_Action
     (Event                 : Account_Block_Event;
      Rejections_After      : Natural;
      Target_Valid          : Boolean;
      Instance_Blocked      : Boolean;
      Manually_Blocked      : Boolean;
      Automatically_Blocked : Boolean) return Account_Block_Action
   with
     Global => null,
     Post =>
       Select_Action'Result =
         (if not Target_Valid
          then Keep_State
          elsif Event = Remote_Unblock and then Automatically_Blocked
          then Remove_Automatic_Block
          elsif Event = Delivery_Accepted
          then Reset_Rejections
          elsif Instance_Blocked
            or else Manually_Blocked
            or else Automatically_Blocked
          then Keep_State
          elsif Event = Remote_Block
          then Create_Automatic_Block
          elsif Event = Follow_Maturity_Failed
          then Create_Automatic_Block
          elsif Event = Delivery_Block_Rejected
            and then Rejections_After >= Auto_Block_Rejection_Threshold
          then Create_Automatic_Block
          elsif Event = Delivery_Block_Rejected
          then Increment_Rejections
          else Keep_State);
end Stabbypossum_Account_Block_Helpers;
