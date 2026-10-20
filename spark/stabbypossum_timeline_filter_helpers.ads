package Stabbypossum_Timeline_Filter_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Timeline_Filter_Mode is
     (Public_Filter,
      Home_Filter,
      Federated_Filter);

   Max_List_References : constant Positive := 4_096;
   Max_List_Reference_Bytes : constant Positive := 1_048_576;

   function List_Status_Selected
     (Author_Is_Member, Booster_Is_Member : Boolean) return Boolean is
     (Author_Is_Member or else Booster_Is_Member)
     with Global => null;

   function Timeline_Filter_Name (Mode : Timeline_Filter_Mode) return String
     with
       Global => null,
       Post =>
         (case Mode is
            when Public_Filter => Timeline_Filter_Name'Result = "public",
            when Home_Filter => Timeline_Filter_Name'Result = "home",
            when Federated_Filter =>
              Timeline_Filter_Name'Result = "federated");

end Stabbypossum_Timeline_Filter_Helpers;
