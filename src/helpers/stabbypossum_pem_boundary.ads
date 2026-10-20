with Ada.Strings.Unbounded;

with Stabbypossum_PEM_Helpers;

package Stabbypossum_PEM_Boundary is
   function Normalize_Public_Key_PEM
     (Input  : String;
      Output : out Ada.Strings.Unbounded.Unbounded_String)
      return Stabbypossum_PEM_Helpers.PEM_Check_Result;

   function Normalize_Private_Key_PEM
     (Input  : String;
      Output : out Ada.Strings.Unbounded.Unbounded_String)
      return Stabbypossum_PEM_Helpers.PEM_Check_Result;

   function Key_Pair_Matches
     (Private_Key, Public_Key : String) return Boolean;
end Stabbypossum_PEM_Boundary;
