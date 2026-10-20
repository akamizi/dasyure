package Stabbypossum_FS_Test_Hooks is
   --  Deterministic crash-boundary injection for the spool self-test only.
   --  Production callers never arm this controller; Arm rejects use unless
   --  the existing explicit spool-selftest environment gate is enabled.
   type Fault_Point is
     (No_Fault,
      Before_Create,
      After_Create,
      Before_Write,
      After_Write,
      Before_File_Sync,
      After_File_Sync,
      Before_Rename,
      After_Rename,
      Before_Directory_Sync,
      After_Directory_Sync,
      Before_Unlink,
      After_Unlink);

   procedure Arm
     (Point      : Fault_Point;
      Occurrence : Positive := 1);
   procedure Reset;
   function Trip (Point : Fault_Point) return Boolean;
end Stabbypossum_FS_Test_Hooks;
