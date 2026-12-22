package Dasyure_FS_Test_Hooks is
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

   --  A filesystem call that hangs, as one on a stuck NFS server does:
   --  the next call at Point on a path containing Match waits Seconds
   --  first.  Once, and for the self-tests only, as Arm.
   type Stall_Point is (Stall_Listing, Stall_Rename);
   procedure Arm_Stall
     (Point   : Stall_Point;
      Match   : String;
      Seconds : Duration);
   procedure Stall (Point : Stall_Point; Path : String);

   --  Called by the spool's Move_File between a rename that found
   --  "missing" and its look at the target folder: a selftest makes the
   --  folder there, as another folder's thread can (doc/spool-threads.md).
   type Hook_Procedure is access procedure;
   After_Missed_Move : Hook_Procedure := null with Atomic;
end Dasyure_FS_Test_Hooks;
