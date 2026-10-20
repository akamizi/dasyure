package body Stabbypossum_Local_Delivery_State_Helpers
  with SPARK_Mode
is

   function Decide_Accounting
     (Existing           : Boolean;
      Existing_Operation : Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;
      Incoming_Operation : Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;
      Live_Count         : Natural) return Accounting_Decision
   is
   begin
      if not Existing then
         if Incoming_Operation =
           Stabbypossum_Local_Delivery_Helpers.Upsert_Operation
         then
            return
              (if Live_Count = Natural'Last
               then Accounting_Invalid else Accounting_Increment);
         end if;
         return Accounting_Unchanged;
      elsif Existing_Operation = Incoming_Operation then
         return Accounting_Unchanged;
      elsif Existing_Operation =
          Stabbypossum_Local_Delivery_Helpers.Delete_Operation
        and then Incoming_Operation =
          Stabbypossum_Local_Delivery_Helpers.Upsert_Operation
      then
         return
           (if Live_Count = Natural'Last
            then Accounting_Invalid else Accounting_Increment);
      elsif Live_Count = 0 then
         return Accounting_Invalid;
      else
         return Accounting_Decrement;
      end if;
   end Decide_Accounting;

   function Count_After
     (Before   : Natural;
      Decision : Accounting_Decision) return Natural
   is
   begin
      case Decision is
         when Accounting_Increment =>
            return Before + 1;
         when Accounting_Decrement =>
            return Before - 1;
         when Accounting_Unchanged =>
            return Before;
         when Accounting_Invalid =>
            return Before;
      end case;
   end Count_After;

   function Decide_Pending_Meta
     (Current_Generation : Natural;
      Prior_Generation   : Natural;
      After_Generation   : Natural;
      Current_Count      : Natural;
      After_Count        : Natural) return Pending_Meta_Decision
   is
      pragma Unreferenced (Current_Count, After_Count);
   begin
      if After_Generation = 0
        or else Prior_Generation = Natural'Last
        or else After_Generation /= Prior_Generation + 1
      then
         return Meta_Conflict;
      elsif Current_Generation > After_Generation then
         return Meta_Already_Ahead;
      elsif Current_Generation = After_Generation then
         return Meta_Already_Applied;
      elsif Current_Generation = Prior_Generation then
         return Meta_Apply_Pending;
      else
         return Meta_Conflict;
      end if;
   end Decide_Pending_Meta;

end Stabbypossum_Local_Delivery_State_Helpers;
