package Stabbypossum_Path_Safety_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Is_Safe_Static_Name (Name : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Safe_Static_Name'Result then
            Name'Length > 0
            and then (for all I in Name'Range => Name (I) /= '/'));

   function Is_Safe_Path_Component (Name : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Safe_Path_Component'Result then
            Name'Length > 0
            and then Name'Length <= 255
            and then Name /= "."
            and then Name /= ".."
            and then
              (for all I in Name'Range =>
                 Name (I) /= '/'
                 and then Name (I) /= '\'
                 and then Name (I) /= ASCII.NUL));

   function Contains_Unsafe_Path (Value : String) return Boolean
     with Global => null;

end Stabbypossum_Path_Safety_Helpers;
