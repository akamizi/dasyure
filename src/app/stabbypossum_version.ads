package Stabbypossum_Version is
   Product_Name          : constant String := "Stabbypossum";
   NodeInfo_Product_Name : constant String := "stabbypossum";
   Repository            : constant String :=
     "https://git.keinpfusch.net/loweel/stabbypossum";

   --  Semantic versioning: the codename rides as build metadata, which
   --  whoever compares versions ignores.
   Version               : constant String := "1.4.31";
   Codename              : constant String := "misericorde";
   Full_Version          : constant String := Version & "+" & Codename;
   Product_Token         : constant String := Product_Name & "/" & Full_Version;

   function Build return String;
   function Runtime_Product_Token return String;
end Stabbypossum_Version;
