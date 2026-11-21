--  What the machine gives this process: room on the data volume and
--  memory in use, for the Stats page.
package Stabbypossum_Host_Resources is

   type Disk_Space is record
      Known       : Boolean := False;
      Free_Bytes  : Long_Long_Integer := 0;
      Total_Bytes : Long_Long_Integer := 0;
   end record;

   --  The filesystem holding Path.
   function Disk (Path : String) return Disk_Space;

   --  Resident memory of this process in bytes, 0 when unknown.
   function Resident_Bytes return Long_Long_Integer;

   --  The anonymous part of it (RssAnon: heap, stacks, private maps; no
   --  file pages), 0 when unknown.
   function Anonymous_Bytes return Long_Long_Integer;

   --  Bytes this process holds from the C library's malloc (its live
   --  heap, without what the arenas keep free); -1 when the C library
   --  cannot say.
   function Heap_In_Use return Long_Long_Integer;

   --  False when the C library refused to share its heap arenas among
   --  the threads, set before the program starts (disk_bridge.c).
   function Arenas_Limited return Boolean;

   --  Hands the free memory the C library keeps back to the system.
   procedure Return_Free_Memory;

end Stabbypossum_Host_Resources;
