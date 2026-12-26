package Dasyure_Version is
   Product_Name          : constant String := "Dasyure";
   NodeInfo_Product_Name : constant String := "dasyure";
   Repository            : constant String :=
     "https://github.com/akamizi/dasyure";

   --  Semantic versioning: the codename rides as build metadata, which
   --  whoever compares versions ignores.
   Version               : constant String := "1.4.44";
   Codename              : constant String := "langseax";
   Full_Version          : constant String := Version & "+" & Codename;
   Product_Token         : constant String := Product_Name & "/" & Full_Version;

   function Build return String;
   function Runtime_Product_Token return String;
end Dasyure_Version;
