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

end Stabbypossum_Host_Resources;
