package body Stabbypossum_Timeline_Filter_Helpers
  with SPARK_Mode
is

   function Timeline_Filter_Name (Mode : Timeline_Filter_Mode) return String
   is
   begin
      case Mode is
         when Public_Filter =>
            return "public";
         when Home_Filter =>
            return "home";
         when Federated_Filter =>
            return "federated";
      end case;
   end Timeline_Filter_Name;

end Stabbypossum_Timeline_Filter_Helpers;
