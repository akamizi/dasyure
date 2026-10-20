package Stabbypossum_Webfinger_Alias_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Alias_Length : constant Positive := 320;
   Max_Aliases      : constant Positive := 32;

   function Valid (Value : String) return Boolean
     with Global => null;

   function UID (Value : String) return String
     with
       Global => null,
       Pre    => Value'Length <= Max_Alias_Length and then Valid (Value);

   function Host (Value : String) return String
     with
       Global => null,
       Pre    => Value'Length <= Max_Alias_Length and then Valid (Value);

   function Normalize (Value : String) return String
     with
       Global => null,
       Pre    => Value'Length <= Max_Alias_Length and then Valid (Value),
       Post   => Normalize'Result'Length <= Max_Alias_Length;

   function Can_Add (Current_Count : Natural) return Boolean
     with
       Global => null,
       Post => Can_Add'Result = (Current_Count < Max_Aliases);
end Stabbypossum_Webfinger_Alias_Helpers;
