package Stabbypossum_Spool_V2_Runtime is
   --  One fencing generation is shared by every spool-v2 publisher,
   --  sanitizer and business worker in this process.  A component must not
   --  invent its own generation: recovery treats every different generation
   --  as stale ownership.
   function Generation return String;
end Stabbypossum_Spool_V2_Runtime;
