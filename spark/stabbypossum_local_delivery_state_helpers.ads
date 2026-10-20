with Stabbypossum_Local_Delivery_Helpers;

package Stabbypossum_Local_Delivery_State_Helpers
  with SPARK_Mode
is
   pragma Pure;
   use type Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;

   type Accounting_Decision is
     (Accounting_Unchanged,
      Accounting_Increment,
      Accounting_Decrement,
      Accounting_Invalid);

   function Decide_Accounting
     (Existing           : Boolean;
      Existing_Operation : Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;
      Incoming_Operation : Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;
      Live_Count         : Natural) return Accounting_Decision
   with
     Global => null,
     Post =>
       (if Decide_Accounting'Result = Accounting_Decrement
        then Existing
          and then Existing_Operation =
            Stabbypossum_Local_Delivery_Helpers.Upsert_Operation
          and then Incoming_Operation =
            Stabbypossum_Local_Delivery_Helpers.Delete_Operation
          and then Live_Count > 0);

   function Count_After
     (Before   : Natural;
      Decision : Accounting_Decision) return Natural
   with
     Global => null,
     Pre =>
       Decision /= Accounting_Invalid
       and then (if Decision = Accounting_Increment
                 then Before < Natural'Last)
       and then (if Decision = Accounting_Decrement then Before > 0),
     Post =>
       (case Decision is
          when Accounting_Increment => Count_After'Result = Before + 1,
          when Accounting_Decrement => Count_After'Result = Before - 1,
          when Accounting_Unchanged => Count_After'Result = Before,
          when Accounting_Invalid => False);

   type Pending_Meta_Decision is
     (Meta_Already_Ahead,
      Meta_Already_Applied,
      Meta_Apply_Pending,
      Meta_Conflict);

   function Decide_Pending_Meta
     (Current_Generation : Natural;
      Prior_Generation   : Natural;
      After_Generation   : Natural;
      Current_Count      : Natural;
      After_Count        : Natural) return Pending_Meta_Decision
   with
     Global => null,
     Post =>
       (if Decide_Pending_Meta'Result = Meta_Apply_Pending
        then Current_Generation = Prior_Generation
          and then After_Generation = Prior_Generation + 1);

end Stabbypossum_Local_Delivery_State_Helpers;
